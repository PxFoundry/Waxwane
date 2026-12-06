import Foundation

/// Records the running `cswap auto` child's pid and start time, so a launch after Waxwane was killed or
/// crashed can stop the orphan before starting its own (spec §4: never two auto-switch engines). The
/// start time tells the orphan apart from a later process that was given the same pid.
public struct AutoSwitchPIDFile: Sendable {
    public struct Record: Equatable, Sendable {
        public var pid: Int32
        /// Nil in a record written before start times were kept; such a record can't be trusted.
        public var startTime: ProcessStartTime?

        public init(pid: Int32, startTime: ProcessStartTime?) {
            self.pid = pid
            self.startTime = startTime
        }
    }

    public let url: URL
    private let inspector: any ProcessInspecting

    public init(url: URL, inspector: any ProcessInspecting = SystemProcessInspector()) {
        self.url = url
        self.inspector = inspector
    }

    /// The record, or nil if there is none or the file can't be read as one.
    ///
    /// The file holds `pid seconds microseconds`, or just `pid` if written by an earlier Waxwane.
    public func read() -> Record? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let fields = text.split(whereSeparator: \.isWhitespace)
        guard let pid = fields.first.flatMap({ Int32($0) }), pid > 1 else { return nil }
        switch fields.count {
        case 1:
            return Record(pid: pid, startTime: nil)
        case 3:
            guard let seconds = Int64(fields[1]), let microseconds = Int64(fields[2]) else { return nil }
            return Record(pid: pid, startTime: ProcessStartTime(seconds: seconds, microseconds: microseconds))
        default:
            return nil
        }
    }

    /// Records `pid` with its start time; a process whose start time can't be read has gone, and leaves
    /// no record.
    func record(_ pid: Int32) {
        guard let start = inspector.startTime(of: pid) else {
            remove()
            return
        }
        try? Data("\(pid) \(start.seconds) \(start.microseconds)\n".utf8).write(to: url, options: .atomic)
    }

    /// Removes the record if it still names `pid`.
    func clear(_ pid: Int32) {
        guard read()?.pid == pid else { return }
        remove()
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
