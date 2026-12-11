/**
 * [INPUT]: depends on Foundation Data
 * [OUTPUT]: provides UTF8LineSplitter
 * [POS]: internal byte-to-compatibility-line adapter for OpenMinis/Execution; used only by the legacy shell adapter
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Incremental newline splitter over bytes. Keeping partial bytes as Data
/// avoids corrupting UTF-8 when a multibyte scalar straddles a pipe chunk;
/// newline itself cannot appear inside a UTF-8 multibyte sequence.
struct UTF8LineSplitter: Sendable {
    private var pending = Data()

    mutating func append(_ chunk: Data) -> [String] {
        pending.append(chunk)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let lineData = pending[..<newline]
            var line = String(decoding: lineData, as: UTF8.self)
            if line.hasSuffix("\r") {
                line.removeLast()
            }
            lines.append(line)
            pending.removeSubrange(...newline)
        }
        return lines
    }

    mutating func finish() -> [String] {
        guard !pending.isEmpty else { return [] }
        var line = String(decoding: pending, as: UTF8.self)
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        pending.removeAll()
        return [line]
    }
}
