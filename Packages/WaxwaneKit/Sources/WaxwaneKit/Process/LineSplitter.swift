import Foundation

/// Splits a byte stream into lines as it arrives. Lines are returned without their `\n` or `\r\n`.
struct LineSplitter {
    private var buffer = Data()

    /// Adds `chunk` and returns the lines it completes.
    mutating func append(_ chunk: some DataProtocol) -> [String] {
        buffer.append(contentsOf: chunk)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(Self.line(buffer[buffer.startIndex..<newline]))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        return lines
    }

    /// The unterminated last line at end of input, if any; afterwards the splitter is empty.
    mutating func finish() -> String? {
        defer { buffer = Data() }
        return buffer.isEmpty ? nil : Self.line(buffer[...])
    }

    private static func line(_ bytes: Data.SubSequence) -> String {
        var bytes = bytes
        if bytes.last == UInt8(ascii: "\r") { bytes = bytes.dropLast() }
        return String(decoding: bytes, as: UTF8.self)
    }
}
