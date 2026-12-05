import Darwin

/// Read-only facts about running processes, and a way to signal one.
public protocol ProcessInspecting: Sendable {
    func isAlive(_ pid: pid_t) -> Bool
    /// The process's executable path and arguments (`argv`, including `argv[0]`), or nil if they can't be read.
    func commandLine(of pid: pid_t) -> (executable: String, arguments: [String])?
    func parent(of pid: pid_t) -> pid_t?
    func signal(_ pid: pid_t, _ signal: Int32)
}

/// Inspects processes with `sysctl`.
public struct SystemProcessInspector: ProcessInspecting {
    public init() {}

    public func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Reads `KERN_PROCARGS2`: `argc`, the executable path, padding, then `argc` NUL-terminated arguments.
    public func commandLine(of pid: pid_t) -> (executable: String, arguments: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }

        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var strings: [String] = []
        var index = MemoryLayout<Int32>.size
        // The executable path, then as many arguments as `argc` says; runs of NULs separate them.
        while strings.count < Int(argc) + 1, index < size {
            guard let end = buffer[index..<size].firstIndex(of: 0) else { break }
            strings.append(String(decoding: buffer[index..<end], as: UTF8.self))
            index = end
            while index < size, buffer[index] == 0 { index += 1 }
        }
        guard strings.count == Int(argc) + 1 else { return nil }
        return (strings[0], Array(strings.dropFirst()))
    }

    public func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    public func signal(_ pid: pid_t, _ signal: Int32) {
        kill(pid, signal)
    }
}
