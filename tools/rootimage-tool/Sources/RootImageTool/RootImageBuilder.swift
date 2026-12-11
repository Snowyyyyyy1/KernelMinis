/**
 * [INPUT]: depends on SwiptermKit LinuxRootImageBuilder, pinned Alpine/input helper files, and the hash-pinned production overlay catalog
 * [OUTPUT]: builds the repeatable openminis-root root image directory with swipterm.json metadata v2 and root.ext4
 * [POS]: build orchestration component of tools/rootimage-tool. It owns input verification, staging, overlay construction, and artifact replacement.
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import Foundation
import SwiptermKit

enum RootImageBuilder {
    private static let alpineURL = URL(string: "https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/aarch64/alpine-minirootfs-3.21.0-aarch64.tar.gz")!
    private static let alpineSHA256 = "f31202c4070c4ef7de9e157e1bd01cb4da3a2150035d74ea5372c5e86f1efac1"
    private static let helperSHA256 = OverlayCatalog.minisSessionExecSHA256
    private static let overlayMtime: UInt64 = 1_733_400_000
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

    static func build(_ configuration: BuildConfiguration) async throws {
        let fileManager = FileManager.default
        let artifactRoot = configuration.base.appendingPathComponent("out").standardizedFileURL.path
        guard configuration.output.path.hasPrefix(artifactRoot + "/") else {
            throw BuilderFailure.unsafeOutput(configuration.output.path)
        }
        try fileManager.createDirectory(at: configuration.input.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: configuration.work, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: configuration.output.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: configuration.output.path), !configuration.force {
            throw BuilderFailure.outputExists(configuration.output.path)
        }

        let inputHash = try await ensureInput(at: configuration.input, allowDownload: configuration.downloadInput)
        print("input=\(configuration.input.path)")
        print("input_sha256=\(inputHash)")

        let helper = try loadHelper(at: configuration.helper)
        try validateOverlayInputTree(at: configuration.overlay)
        let overlay = try makeOverlay(helper: helper, overlayRoot: configuration.overlay)
        let overlayURL = configuration.work.appendingPathComponent("openminis-overlay.tar")
        try overlay.archive.write(to: overlayURL, options: .atomic)

        let staging = configuration.work.appendingPathComponent("openminis-root.stage", isDirectory: true)
        if fileManager.fileExists(atPath: staging.path) {
            try fileManager.removeItem(at: staging)
        }
        defer {
            if fileManager.fileExists(atPath: staging.path) {
                try? fileManager.removeItem(at: staging)
            }
        }

        do {
            let builder = try LinuxRootImageBuilder(root: staging)
            try await builder.add(.archive(at: configuration.input)) { _ in }
            try await builder.add(.archive(at: overlayURL)) { _ in }
            try validateBaseImage(builder)
            try validateProductionOverlay(builder, overlay: overlay)
            try validateInstalledHelper(builder, helper: helper)
            try await builder.finish()
        }

        try install(stagedRoot: staging, at: configuration.output, force: configuration.force, work: configuration.work)

        let disk = try ImageDiskUsage.file(at: configuration.output.appendingPathComponent("root.ext4"))
        let directory = try ImageDiskUsage.rootDirectory(at: configuration.output)
        guard disk.logicalBytes == expectedRootLogicalBytes else {
            throw BuilderFailure.invalidArtifact("root.ext4 logical size is \(disk.logicalBytes), expected \(expectedRootLogicalBytes)")
        }
        guard disk.allocatedBytes <= maximumSparseAllocatedBytes else {
            throw BuilderFailure.invalidArtifact("root.ext4 allocated size is \(disk.allocatedBytes), above sparse limit \(maximumSparseAllocatedBytes)")
        }
        print("output=\(configuration.output.path)")
        print("helper=present sha256=\(helper.sha256)")
        print("overlay_source=\(OverlayCatalog.provenance)")
        print("overlay_input_tree_sha256=\(overlay.inputTreeSHA256)")
        print("overlay_file_count=\(overlay.outputs.count)")
        print("profile_hook_sha256=\(DigestAndELF.sha256(OverlayCatalog.productionProfileData()))")
        print("mountpoints=\(mountpoints.count)")
        print("root_ext4_logical_bytes=\(disk.logicalBytes)")
        print("root_ext4_allocated_bytes=\(disk.allocatedBytes)")
        print("root_directory_logical_bytes=\(directory.logicalBytes)")
        print("root_directory_allocated_bytes=\(directory.allocatedBytes)")
        print("build=PASS")
    }

    private static func ensureInput(at input: URL, allowDownload: Bool) async throws -> String {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: input.path) {
            let hash = try DigestAndELF.sha256(contentsOf: input)
            guard hash == alpineSHA256 else {
                throw BuilderFailure.inputHashMismatch(path: input.path, expected: alpineSHA256, actual: hash)
            }
            return hash
        }
        guard allowDownload else {
            throw BuilderFailure.missingInput(input.path)
        }
        let (data, response) = try await URLSession.shared.data(from: alpineURL)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw BuilderFailure.downloadStatus(http.statusCode)
        }
        let hash = DigestAndELF.sha256(data)
        guard hash == alpineSHA256 else {
            throw BuilderFailure.inputHashMismatch(path: alpineURL.absoluteString, expected: alpineSHA256, actual: hash)
        }
        let partial = input.appendingPathExtension("partial")
        try data.write(to: partial, options: .atomic)
        if fileManager.fileExists(atPath: input.path) {
            try fileManager.removeItem(at: input)
        }
        try fileManager.moveItem(at: partial, to: input)
        return hash
    }

    private static func loadHelper(at url: URL) throws -> HelperPayload {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw BuilderFailure.missingHelper(url.path)
        }
        let data = try Data(contentsOf: url)
        guard DigestAndELF.isELF64AArch64(data) else {
            throw BuilderFailure.invalidHelper(url.path)
        }
        let hash = DigestAndELF.sha256(data)
        guard hash == helperSHA256 else {
            throw BuilderFailure.helperHashMismatch(path: url.path, expected: helperSHA256, actual: hash)
        }
        return HelperPayload(data: data, sha256: hash)
    }

    private static func validateOverlayInputTree(at overlayRoot: URL) throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: overlayRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw BuilderFailure.missingOverlayRoot(overlayRoot.path)
        }
        guard let enumerator = fileManager.enumerator(
            at: overlayRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        ) else {
            throw BuilderFailure.missingOverlayRoot(overlayRoot.path)
        }

        let rootPath = overlayRoot.standardizedFileURL.path
        var actualFiles = Set<String>()
        var specialFiles: [String] = []
        for case let url as URL in enumerator {
            let standardized = url.standardizedFileURL.path
            guard standardized.hasPrefix(rootPath + "/") else {
                continue
            }
            let relativePath = String(standardized.dropFirst(rootPath.count + 1))
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                specialFiles.append(relativePath)
            } else if values.isRegularFile == true {
                actualFiles.insert(relativePath)
            } else if values.isDirectory != true {
                specialFiles.append(relativePath)
            }
        }

        let expectedFiles = OverlayCatalog.expectedSourcePaths
        let missing = expectedFiles.subtracting(actualFiles).sorted()
        let unexpected = actualFiles.subtracting(expectedFiles).sorted()
        guard missing.isEmpty, unexpected.isEmpty, specialFiles.isEmpty else {
            throw BuilderFailure.overlayTreeMismatch(missing: missing, unexpected: unexpected, special: specialFiles.sorted())
        }
    }

    private static func makeOverlay(helper: HelperPayload, overlayRoot: URL) throws -> OverlayPayload {
        var writer = TarWriter()
        for directory in OverlayCatalog.directories.sorted(by: { $0.path < $1.path }) {
            writer.addDirectory(path: directory.path, permissions: directory.permissions, mtime: overlayMtime)
        }

        var outputs: [ProductionOverlayOutput] = []
        for file in OverlayCatalog.files.sorted(by: { $0.outputPath < $1.outputPath }) {
            let sourceURL = overlayRoot.appendingPathComponent(file.sourcePath)
            let sourceData = try Data(contentsOf: sourceURL)
            let inputHash = DigestAndELF.sha256(sourceData)
            guard inputHash == file.inputSHA256 else {
                throw BuilderFailure.overlayHashMismatch(path: file.sourcePath, expected: file.inputSHA256, actual: inputHash)
            }
            let outputData = OverlayCatalog.outputData(for: file, sourceData: sourceData)
            outputs.append(ProductionOverlayOutput(
                path: file.outputPath,
                sha256: DigestAndELF.sha256(outputData),
                byteCount: outputData.count,
                permissions: file.permissions
            ))
            writer.addFile(path: file.outputPath, contents: outputData, permissions: file.permissions, mtime: overlayMtime)
        }

        writer.addFile(
            path: "usr/local/sbin/minis-session-exec",
            contents: helper.data,
            permissions: 0o755,
            mtime: overlayMtime
        )

        let inputTreeHash = OverlayCatalog.inputTreeSHA256()
        let manifest = OverlayCatalog.imageManifest(
            inputTreeSHA256: inputTreeHash,
            helperSHA256: helper.sha256,
            alpineSHA256: alpineSHA256
        )
        writer.addFile(path: "etc/minis-root-image", contents: Data(manifest.utf8), mtime: overlayMtime)
        return OverlayPayload(
            archive: writer.archiveData(),
            inputTreeSHA256: inputTreeHash,
            outputs: outputs.sorted(by: { $0.path < $1.path })
        )
    }

    private static func validateBaseImage(_ builder: LinuxRootImageBuilder) throws {
        for path in ["/bin/sh", "/bin/busybox", "/sbin/apk", "/etc/passwd", "/etc/group", "/etc/shadow", "/etc/os-release"] {
            guard try builder.contents(of: path) != nil else {
                throw BuilderFailure.missingGuestFile(path)
            }
        }
        guard let shell = try builder.contents(of: "/bin/sh"), DigestAndELF.isELF64AArch64(shell) else {
            throw BuilderFailure.invalidGuestFile("/bin/sh")
        }
        guard let apk = try builder.contents(of: "/sbin/apk"), DigestAndELF.isELF64AArch64(apk) else {
            throw BuilderFailure.invalidGuestFile("/sbin/apk")
        }
        guard let passwdData = try builder.contents(of: "/etc/passwd"),
              String(decoding: passwdData, as: UTF8.self).contains("root:x:0:0:")
        else {
            throw BuilderFailure.invalidGuestFile("/etc/passwd")
        }
        guard let releaseData = try builder.contents(of: "/etc/os-release"),
              String(decoding: releaseData, as: UTF8.self).contains("Alpine Linux")
        else {
            throw BuilderFailure.invalidGuestFile("/etc/os-release")
        }
        guard let entries = try builder.contentsOfDirectory(at: "/var/minis") else {
            throw BuilderFailure.missingGuestFile("/var/minis")
        }
        let expected = Set(mountpoints)
        guard Set(entries) == expected else {
            throw BuilderFailure.invalidGuestFile("/var/minis")
        }
        for mountpoint in mountpoints {
            guard try builder.contentsOfDirectory(at: "/var/minis/\(mountpoint)")?.isEmpty == true else {
                throw BuilderFailure.invalidGuestFile("/var/minis/\(mountpoint)")
            }
        }
        guard try builder.contentsOfDirectory(at: "/run/host-bin")?.isEmpty == true else {
            throw BuilderFailure.invalidGuestFile("/run/host-bin")
        }
    }

    private static func validateProductionOverlay(_ builder: LinuxRootImageBuilder, overlay: OverlayPayload) throws {
        for output in overlay.outputs {
            let guestPath = "/" + output.path
            if output.byteCount == 0 {
                let parent = "/" + deletingLastPathComponent(output.path)
                guard try builder.contentsOfDirectory(at: parent)?.contains(lastPathComponent(output.path)) == true else {
                    throw BuilderFailure.missingGuestFile(guestPath)
                }
                continue
            }
            guard let installed = try builder.contents(of: guestPath),
                  let expectedByteCount = output.byteCount,
                  installed.count == expectedByteCount,
                  DigestAndELF.sha256(installed) == output.sha256
            else {
                throw BuilderFailure.invalidGuestFile(guestPath)
            }
            if output.permissions & 0o111 != 0 {
                guard installed.starts(with: Data("#!".utf8)) || DigestAndELF.isELF64AArch64(installed) else {
                    throw BuilderFailure.invalidGuestFile(guestPath)
                }
            }
        }
        guard let manifest = try builder.contents(of: "/etc/minis-root-image"),
              String(decoding: manifest, as: UTF8.self).contains("format=openminis-production-root-v1")
        else {
            throw BuilderFailure.invalidGuestFile("/etc/minis-root-image")
        }
    }

    private static func validateInstalledHelper(_ builder: LinuxRootImageBuilder, helper: HelperPayload) throws {
        guard let installed = try builder.contents(of: "/usr/local/sbin/minis-session-exec"),
              DigestAndELF.sha256(installed) == helper.sha256
        else {
            throw BuilderFailure.invalidGuestFile("/usr/local/sbin/minis-session-exec")
        }
    }

    private static func install(stagedRoot: URL, at output: URL, force: Bool, work: URL) throws {
        let fileManager = FileManager.default
        var backup: URL?
        if fileManager.fileExists(atPath: output.path) {
            guard force else {
                throw BuilderFailure.outputExists(output.path)
            }
            let replacement = work.appendingPathComponent("openminis-root.replaced-\(UUID().uuidString)", isDirectory: true)
            try fileManager.moveItem(at: output, to: replacement)
            backup = replacement
        }
        do {
            try fileManager.moveItem(at: stagedRoot, to: output)
            if let backup {
                try fileManager.removeItem(at: backup)
            }
        } catch {
            if let backup, !fileManager.fileExists(atPath: output.path) {
                try? fileManager.moveItem(at: backup, to: output)
            }
            throw error
        }
    }

    private static func deletingLastPathComponent(_ path: String) -> String {
        guard let index = path.lastIndex(of: "/") else {
            return ""
        }
        return String(path[..<index])
    }

    private static func lastPathComponent(_ path: String) -> String {
        guard let index = path.lastIndex(of: "/") else {
            return path
        }
        return String(path[path.index(after: index)...])
    }

    private struct HelperPayload {
        let data: Data
        let sha256: String
    }

    private struct OverlayPayload {
        let archive: Data
        let inputTreeSHA256: String
        let outputs: [ProductionOverlayOutput]
    }
}

enum BuilderFailure: LocalizedError {
    case missingInput(String)
    case inputHashMismatch(path: String, expected: String, actual: String)
    case downloadStatus(Int)
    case missingHelper(String)
    case invalidHelper(String)
    case helperHashMismatch(path: String, expected: String, actual: String)
    case missingOverlayRoot(String)
    case overlayTreeMismatch(missing: [String], unexpected: [String], special: [String])
    case overlayHashMismatch(path: String, expected: String, actual: String)
    case missingGuestFile(String)
    case invalidGuestFile(String)
    case invalidArtifact(String)
    case outputExists(String)
    case unsafeOutput(String)

    var errorDescription: String? {
        switch self {
        case let .missingInput(path):
            "Alpine input is missing at \(path); rerun without --no-download or place the pinned tarball there."
        case let .inputHashMismatch(path, expected, actual):
            "SHA256 mismatch for \(path): expected \(expected), got \(actual)."
        case let .downloadStatus(status):
            "Alpine download failed with HTTP status \(status)."
        case let .missingHelper(path):
            "The pinned minis-session-exec helper is missing at \(path)."
        case let .invalidHelper(path):
            "Helper at \(path) is not an ELF64 aarch64 executable image."
        case let .helperHashMismatch(path, expected, actual):
            "SHA256 mismatch for helper \(path): expected \(expected), got \(actual)."
        case let .missingOverlayRoot(path):
            "Production overlay input directory is missing at \(path)."
        case let .overlayTreeMismatch(missing, unexpected, special):
            "Production overlay input tree mismatch: missing=\(missing.joined(separator: ",")) unexpected=\(unexpected.joined(separator: ",")) special=\(special.joined(separator: ","))."
        case let .overlayHashMismatch(path, expected, actual):
            "SHA256 mismatch for production overlay input \(path): expected \(expected), got \(actual)."
        case let .missingGuestFile(path):
            "Constructed root image is missing \(path)."
        case let .invalidGuestFile(path):
            "Constructed root image has invalid contents at \(path)."
        case let .invalidArtifact(message):
            "Constructed root image artifact is invalid: \(message)."
        case let .outputExists(path):
            "Output already exists at \(path); rerun with --force to replace the generated artifact."
        case let .unsafeOutput(path):
            "Refusing to use \(path) as output; build outputs must stay inside the rootimage-production out directory."
        }
    }
}
