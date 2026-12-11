/**
 * [INPUT]: depends on SwiptermKit LinuxRootImage and LinuxArchiveReader plus the built production root image artifact
 * [OUTPUT]: verifies metadata, direct file reads, production overlay bytes, empty /var/minis mountpoints, helper identity, and sparse disk usage
 * [POS]: artifact inspection component of tools/rootimage-tool. It exports a temporary copy under work for directory listing.
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import Foundation
import SwiptermKit

enum RootImageInspector {
    private static let expectedRootLogicalBytes: UInt64 = 64 << 30
    private static let maximumSparseAllocatedBytes: UInt64 = 64 << 20
    private static let mountpoints = [
        "attachments",
        "offloads",
        "workspace",
        "browser",
        "memory",
        "skills",
        "shared",
        "mcp-servers",
        "mounts",
    ]

    static func inspect(_ configuration: InspectConfiguration) async throws {
        let root = configuration.root
        let installed = LinuxRootImage.isInstalled(at: root)
        print("root=\(root.path)")
        print("isInstalled=\(installed ? "true" : "false")")
        guard installed else {
            throw InspectionFailure.notInstalled(root.path)
        }

        let metadataURL = root.appendingPathComponent("swipterm.json")
        let metadataBytes = try Data(contentsOf: metadataURL)
        let metadataHash = DigestAndELF.sha256(metadataBytes)
        let metadataText = String(decoding: metadataBytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        print("swipterm_json=\(metadataText)")
        print("swipterm_json_sha256=\(metadataHash)")
        let metadata = try JSONDecoder().decode(SwiptermMetadata.self, from: metadataBytes)
        guard metadata.version == 2, metadata.disk == "root.ext4" else {
            throw InspectionFailure.invalidFile("swipterm.json")
        }
        print("metadata=version2 disk=root.ext4")

        let disk = try ImageDiskUsage.file(at: root.appendingPathComponent("root.ext4"))
        let directory = try ImageDiskUsage.rootDirectory(at: root)
        print("root_ext4_logical_bytes=\(disk.logicalBytes)")
        print("root_ext4_allocated_bytes=\(disk.allocatedBytes)")
        print("root_directory_logical_bytes=\(directory.logicalBytes)")
        print("root_directory_allocated_bytes=\(directory.allocatedBytes)")
        guard disk.logicalBytes == expectedRootLogicalBytes else {
            throw InspectionFailure.invalidFile("root.ext4 logical size")
        }
        guard disk.allocatedBytes < disk.logicalBytes, disk.allocatedBytes <= maximumSparseAllocatedBytes else {
            throw InspectionFailure.invalidFile("root.ext4 sparse allocation")
        }
        print("root_ext4_sparse=true allocated_limit_bytes=\(maximumSparseAllocatedBytes)")

        try verifyDirectReads(at: root)
        try verifyProductionOverlayFiles(at: root)
        try verifyHelper(at: root, hostHelper: configuration.helper)
        let entries = try await exportEntries(at: root, work: configuration.work)
        try verifyDirectoryEntries(entries)
        try verifyProductionOverlayExportEntries(entries)
        print("verification=PASS")
    }

    private static func verifyDirectReads(at root: URL) throws {
        guard let shell = try LinuxRootImage.contents(of: "/bin/sh", at: root) else {
            throw InspectionFailure.missingFile("/bin/sh")
        }
        print(
            "read /bin/sh: bytes=\(shell.count) sha256=\(DigestAndELF.sha256(shell)) elf64_aarch64=\(DigestAndELF.isELF64AArch64(shell) ? "true" : "false")"
        )
        guard DigestAndELF.isELF64AArch64(shell) else {
            throw InspectionFailure.invalidFile("/bin/sh")
        }

        guard let passwd = try LinuxRootImage.contents(of: "/etc/passwd", at: root) else {
            throw InspectionFailure.missingFile("/etc/passwd")
        }
        let passwdText = String(decoding: passwd, as: UTF8.self)
        let rootLine = passwdText.split(separator: "\n").first.map(String.init) ?? ""
        print("read /etc/passwd: bytes=\(passwd.count) root_line=\(rootLine)")
        guard rootLine.hasPrefix("root:x:0:0:") else {
            throw InspectionFailure.invalidFile("/etc/passwd")
        }

        for path in ["/etc/group", "/etc/shadow", "/sbin/apk"] {
            guard let data = try LinuxRootImage.contents(of: path, at: root) else {
                throw InspectionFailure.missingFile(path)
            }
            print("read \(path): bytes=\(data.count)")
        }

        guard let release = try LinuxRootImage.contents(of: "/etc/os-release", at: root),
              String(decoding: release, as: UTF8.self).contains("Alpine Linux")
        else {
            throw InspectionFailure.invalidFile("/etc/os-release")
        }
        print("read /etc/os-release: alpine=true")
    }

    private static func verifyProductionOverlayFiles(at root: URL) throws {
        for output in OverlayCatalog.expectedOutputs().sorted(by: { $0.path < $1.path }) {
            let guestPath = "/" + output.path
            guard let data = try LinuxRootImage.contents(of: guestPath, at: root) else {
                if output.sha256 == OverlayCatalog.emptySHA256 {
                    print("overlay_file path=\(guestPath) empty_file_export_check=deferred")
                    continue
                }
                throw InspectionFailure.missingFile(guestPath)
            }
            let actualHash = DigestAndELF.sha256(data)
            guard actualHash == output.sha256 else {
                throw InspectionFailure.invalidFile(guestPath)
            }
            if let expectedByteCount = output.byteCount {
                guard data.count == expectedByteCount else {
                    throw InspectionFailure.invalidFile(guestPath)
                }
            }
            print("overlay_file path=\(guestPath) bytes=\(data.count) sha256=\(actualHash) expected_mode=\(octalMode(output.permissions))")
            if output.permissions & 0o111 != 0 {
                let hasScriptShebang = data.starts(with: Data("#!".utf8))
                let hasELFHeader = DigestAndELF.isELF64AArch64(data)
                guard hasScriptShebang || hasELFHeader else {
                    throw InspectionFailure.invalidFile(guestPath)
                }
                if hasScriptShebang {
                    let firstLine = String(decoding: data.prefix(while: { $0 != 0x0A }), as: UTF8.self)
                    print("overlay_shebang path=\(guestPath) first_line=\(firstLine)")
                }
            }
        }

        guard let manifest = try LinuxRootImage.contents(of: "/etc/minis-root-image", at: root) else {
            throw InspectionFailure.missingFile("/etc/minis-root-image")
        }
        let manifestText = String(decoding: manifest, as: UTF8.self)
        guard manifestText.contains("format=openminis-production-root-v1"),
              manifestText.contains("minis_session_exec=sha256:\(OverlayCatalog.minisSessionExecSHA256)"),
              manifestText.contains("browser_alias_contract=osc1337-minisopenurl-stdout-v1")
        else {
            throw InspectionFailure.invalidFile("/etc/minis-root-image")
        }
        print("overlay_manifest path=/etc/minis-root-image bytes=\(manifest.count) sha256=\(DigestAndELF.sha256(manifest))")
    }

    private static func verifyHelper(at root: URL, hostHelper: URL) throws {
        let hostData = FileManager.default.fileExists(atPath: hostHelper.path) ? try Data(contentsOf: hostHelper) : nil
        guard let guest = try LinuxRootImage.contents(of: "/usr/local/sbin/minis-session-exec", at: root) else {
            throw InspectionFailure.missingFile("/usr/local/sbin/minis-session-exec")
        }
        guard DigestAndELF.isELF64AArch64(guest) else {
            throw InspectionFailure.invalidFile("/usr/local/sbin/minis-session-exec")
        }
        let guestHash = DigestAndELF.sha256(guest)
        guard guestHash == OverlayCatalog.minisSessionExecSHA256 else {
            throw InspectionFailure.helperMismatch("guest SHA256 is \(guestHash), expected pinned \(OverlayCatalog.minisSessionExecSHA256)")
        }
        if let hostData {
            let hostHash = DigestAndELF.sha256(hostData)
            print("helper=present path=/usr/local/sbin/minis-session-exec bytes=\(guest.count) sha256=\(guestHash) host_match=\(hostHash == guestHash ? "true" : "false")")
            guard hostHash == guestHash else {
                throw InspectionFailure.helperMismatch("host and guest helper SHA256 differ")
            }
        } else {
            print("helper=present path=/usr/local/sbin/minis-session-exec bytes=\(guest.count) sha256=\(guestHash) host_match=unavailable")
        }
    }

    private static func exportEntries(at root: URL, work: URL) async throws -> [String: LinuxArchiveReader.Entry] {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let exportURL = work.appendingPathComponent("openminis-inspection-export.tar.gz")
        if FileManager.default.fileExists(atPath: exportURL.path) {
            try FileManager.default.removeItem(at: exportURL)
        }
        try await LinuxRootImage.export(from: root, to: exportURL) { _ in }
        let reader = try LinuxArchiveReader(contentsOf: exportURL)
        var entries: [String: LinuxArchiveReader.Entry] = [:]
        while let entry = try reader.next() {
            entries[normalize(entry.name)] = entry
        }
        print("inspection_export=\(exportURL.path)")
        return entries
    }

    private static func verifyDirectoryEntries(_ entries: [String: LinuxArchiveReader.Entry]) throws {
        guard entries["var/minis"]?.type == .directory else {
            throw InspectionFailure.missingFile("/var/minis")
        }
        for mountpoint in mountpoints {
            guard entries["var/minis/\(mountpoint)"]?.type == .directory else {
                throw InspectionFailure.missingFile("/var/minis/\(mountpoint)")
            }
        }
        let prefix = "var/minis/"
        let children = entries.keys.compactMap { path -> String? in
            guard path.hasPrefix(prefix) else {
                return nil
            }
            let remainder = path.dropFirst(prefix.count)
            guard !remainder.isEmpty, !remainder.contains("/") else {
                return nil
            }
            return String(remainder)
        }.sorted()
        print("list /var/minis: \(children.joined(separator: " "))")
        guard Set(children) == Set(mountpoints) else {
            throw InspectionFailure.invalidFile("/var/minis")
        }
        for mountpoint in mountpoints {
            let mountpointPrefix = "var/minis/\(mountpoint)/"
            let descendants = entries.keys.filter { path in
                path.hasPrefix(mountpointPrefix) && !path.dropFirst(mountpointPrefix.count).isEmpty
            }.count
            print("list /var/minis/\(mountpoint): entries=\(descendants)")
            guard descendants == 0 else {
                throw InspectionFailure.invalidFile("/var/minis/\(mountpoint)")
            }
        }
        guard entries["run/host-bin"]?.type == .directory else {
            throw InspectionFailure.missingFile("/run/host-bin")
        }
        let hostBinChildren = entries.keys.filter { path in
            path.hasPrefix("run/host-bin/") && !path.dropFirst("run/host-bin/".count).isEmpty
        }.count
        print("list /run/host-bin: directory=true entries=\(hostBinChildren)")
        guard hostBinChildren == 0 else {
            throw InspectionFailure.invalidFile("/run/host-bin")
        }
        for path in [
            "usr/local/lib/minis-mcp-cli",
            "usr/local/lib/minis-mcp-cli/transport",
            "usr/local/lib/minis-mcp-cli/utils",
        ] {
            guard entries[path]?.type == .directory else {
                throw InspectionFailure.missingFile("/" + path)
            }
        }
        print("overlay_lib_directories=present path=/usr/local/lib/minis-mcp-cli")
        if entries["usr/local/sbin/minis-session-exec"] != nil {
            print("helper_export_entry=present path=usr/local/sbin/minis-session-exec")
        } else {
            throw InspectionFailure.missingFile("/usr/local/sbin/minis-session-exec")
        }
    }

    private static func verifyProductionOverlayExportEntries(_ entries: [String: LinuxArchiveReader.Entry]) throws {
        for output in OverlayCatalog.expectedOutputs() {
            guard let entry = entries[output.path], entry.type == .regular else {
                throw InspectionFailure.missingFile("/" + output.path)
            }
            if output.sha256 == OverlayCatalog.emptySHA256, entry.size != 0 {
                throw InspectionFailure.invalidFile("/" + output.path)
            }
        }
        print("overlay_export_entries=present count=\(OverlayCatalog.expectedOutputs().count)")
    }

    private static func octalMode(_ mode: UInt32) -> String {
        "0" + String(mode, radix: 8)
    }

    private static func normalize(_ name: String) -> String {
        var path = name
        while path.hasPrefix("./") {
            path.removeFirst(2)
        }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path == "." ? "" : path
    }

    private struct SwiptermMetadata: Decodable {
        let version: Int
        let disk: String
    }
}

enum InspectionFailure: LocalizedError {
    case notInstalled(String)
    case missingFile(String)
    case invalidFile(String)
    case helperMismatch(String)

    var errorDescription: String? {
        switch self {
        case let .notInstalled(path):
            "\(path) is not an installed Swipterm root image."
        case let .missingFile(path):
            "Root image inspection is missing \(path)."
        case let .invalidFile(path):
            "Root image inspection found invalid contents at \(path)."
        case let .helperMismatch(message):
            "Root image helper mismatch: \(message)."
        }
    }
}
