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

    /// Reads `KERN_PROCARGS2`: `argc`, the executable path, NUL padding, then `argc` NUL-terminated arguments.
    public func commandLine(of pid: pid_t) -> (executable: String, arguments: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }

        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        // The executable path, then NUL padding up to the arguments.
        var index = MemoryLayout<Int32>.size
        guard let pathEnd = buffer[index..<size].firstIndex(of: 0) else { return nil }
        let executable = String(decoding: buffer[index..<pathEnd], as: UTF8.self)
        index = pathEnd
        while index < size, buffer[index] == 0 { index += 1 }
        // Each argument ends at a single NUL, so an empty argument is an immediate NUL.
        var arguments: [String] = []
        while arguments.count < argc, index < size {
            guard let end = buffer[index..<size].firstIndex(of: 0) else { break }
            arguments.append(String(decoding: buffer[index..<end], as: UTF8.self))
            index = end + 1
        }
        guard arguments.count == argc else { return nil }
        return (executable, arguments)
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
