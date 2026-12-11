/**
 * [INPUT]: depends on POSIX stat through Darwin and Foundation URLs
 * [OUTPUT]: provides logical and allocated byte measurements for root image files and directories
 * [POS]: disk-size measurement component of tools/rootimage-tool. It reads metadata and never mutates artifacts.
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import Darwin
import Foundation

struct DiskUsage: Sendable {
    let logicalBytes: UInt64
    let allocatedBytes: UInt64
}

enum ImageDiskUsage {
    static func file(at url: URL) throws -> DiskUsage {
        var information = stat()
        let result = url.path.withCString { stat($0, &information) }
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return DiskUsage(logicalBytes: UInt64(bitPattern: information.st_size), allocatedBytes: UInt64(bitPattern: Int64(information.st_blocks)) * 512)
    }

    static func rootDirectory(at root: URL) throws -> DiskUsage {
        let metadata = try file(at: root.appendingPathComponent("swipterm.json"))
        let disk = try file(at: root.appendingPathComponent("root.ext4"))
        return DiskUsage(
            logicalBytes: metadata.logicalBytes + disk.logicalBytes,
            allocatedBytes: metadata.allocatedBytes + disk.allocatedBytes
        )
    }
}
