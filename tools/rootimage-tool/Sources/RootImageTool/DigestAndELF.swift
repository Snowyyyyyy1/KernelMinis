/**
 * [INPUT]: depends on CryptoKit SHA256 and Foundation file handles
 * [OUTPUT]: provides streaming SHA256 digests and ELF64 aarch64 validation
 * [POS]: shared validation utilities of tools/rootimage-tool. It reads files and never writes them.
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import CryptoKit
import Foundation

enum DigestAndELF {
    static func sha256(contentsOf url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hexString(hasher.finalize())
    }

    static func sha256(_ data: Data) -> String {
        hexString(SHA256.hash(data: data))
    }

    static func isELF64AArch64(_ data: Data) -> Bool {
        guard data.count >= 20 else {
            return false
        }
        let machine = UInt16(data[18]) | UInt16(data[19]) << 8
        return data[0] == 0x7F && data[1] == 0x45 && data[2] == 0x4C && data[3] == 0x46 &&
            data[4] == 2 && data[5] == 1 && machine == 183
    }

    private static func hexString(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
