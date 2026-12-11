/**
 * [INPUT]: depends on the OpenMinis execution facade binary pipes, SwiptermKit archive inspection, Foundation file I/O, and RootImageManager image validation
 * [OUTPUT]: exports RootImageUserDataLifecycle, the production /root export and restore implementation for root-image reset backups
 * [POS]: app integration component of src/ios/Execution; it owns backup artifact format and safe guest tar streaming but not reset/quarantine policy
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import SwiptermKit

enum RootImageUserDataError: LocalizedError {
    case invalidImage(URL)
    case exportFailed(String)
    case restoreFailed(String)
    case invalidBackup(String)

    var errorDescription: String? {
        switch self {
        case .invalidImage(let url):
            return "The root image at \(url.path) is not valid, so guest user data cannot be exported."
        case .exportFailed(let message):
            return "Guest /root export failed: \(message)"
        case .restoreFailed(let message):
            return "Guest /root restore failed: \(message)"
        case .invalidBackup(let message):
            return "The root-image user-data backup is invalid: \(message)"
        }
    }
}

private final class ArchiveWriteSink: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var writeError: Error?
    private(set) var byteCount = 0

    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        handle = try FileHandle(forWritingTo: url)
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard writeError == nil else { return }
        do {
            try handle.write(contentsOf: data)
            byteCount += data.count
        } catch {
            writeError = error
        }
    }

    func finish() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        try? handle.close()
        if let writeError {
            throw writeError
        }
        return byteCount
    }
}

private final class ChunkedFileReader: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var finished = false

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
    }

    func next() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return nil }
        let chunk = try? handle.read(upToCount: 1 << 20)
        if let chunk, !chunk.isEmpty {
            return chunk
        }
        finished = true
        try? handle.close()
        return nil
    }
}

/// Production implementation of the legacy `/root` lifecycle contract. The
/// artifact is a small package containing `root.tar` and a manifest. This is
/// intentionally not the legacy loose host directory: ext4 is opaque, while
/// tar preserves the guest file types and permissions needed for a faithful
/// restore. The tar is streamed rather than captured whole in memory.
struct RootImageUserDataLifecycle: Sendable {
    static let archiveName = "root.tar"
    static let manifestName = "backup-manifest.json"
    static let manifestFormat = "openminis-root-user-data-backup-v1"

    let backend: any MinisExecutionBackend

    func exportUserData(imageRoot: URL, destination: URL) async throws -> URL {
        guard RootImageManager.isInstalled(at: imageRoot) else {
            throw RootImageUserDataError.invalidImage(imageRoot)
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            throw RootImageUserDataError.exportFailed("destination already exists: \(destination.path)")
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let archive = destination.appendingPathComponent(Self.archiveName)
        let sink = try ArchiveWriteSink(url: archive)

        let request = ExecutionRequest(
            context: ExecutionContext(
                sessionID: "root-image-maintenance",
                ownerID: "root-image-backup",
                workingDirectory: "/"
            ),
            command: .shell("tar -cf - -C / root"),
            stdin: .none,
            timeout: 3600,
            captureLimit: 4096
        )
        let result = try await backend.run(request) { event in
            if case .stdout(let data) = event {
                sink.append(data)
            }
        }
        let byteCount = try sink.finish()
        guard case .exited(0) = result.termination else {
            try? fm.removeItem(at: destination)
            let stderr = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw RootImageUserDataError.exportFailed("tar exited with status \(result.exitCode): \(stderr)")
        }
        try validateBackupArchive(archive)
        try writeManifest(archiveBytes: byteCount, to: destination)
        return destination
    }

    func restoreUserData(from backup: URL) async throws {
        let archive = backup.appendingPathComponent(Self.archiveName)
        let manifest = backup.appendingPathComponent(Self.manifestName)
        guard FileManager.default.fileExists(atPath: archive.path),
              FileManager.default.fileExists(atPath: manifest.path) else {
            throw RootImageUserDataError.invalidBackup("expected \(Self.archiveName) and \(Self.manifestName) in \(backup.path)")
        }
        try validateManifest(at: manifest)
        try validateBackupArchive(archive)

        let reader = try ChunkedFileReader(url: archive)
        let stdin = AsyncStream<Data> {
            reader.next()
        }
        let request = ExecutionRequest(
            context: ExecutionContext(
                sessionID: "root-image-maintenance",
                ownerID: "root-image-restore",
                workingDirectory: "/"
            ),
            command: .shell("rm -rf /tmp/minis-root-restore && mkdir -p /tmp/minis-root-restore && tar -xf - -C /tmp/minis-root-restore && test -d /tmp/minis-root-restore/root && rm -rf /root && mv /tmp/minis-root-restore/root /root && rm -rf /tmp/minis-root-restore"),
            stdin: .stream(stdin),
            timeout: 3600,
            captureLimit: 4096
        )
        let result = try await backend.run(request) { _ in }
        guard case .exited(0) = result.termination else {
            let stderr = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw RootImageUserDataError.restoreFailed("tar exited with status \(result.exitCode): \(stderr)")
        }
    }

    private func writeManifest(archiveBytes: Int, to destination: URL) throws {
        let manifest: [String: Any] = [
            "format": Self.manifestFormat,
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "source": "guest:/root",
            "archive": Self.archiveName,
            "archiveBytes": archiveBytes,
            "semantics": "restore replaces guest /root",
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: destination.appendingPathComponent(Self.manifestName), options: [.atomic])
    }

    private func validateManifest(at url: URL) throws {
        do {
            let data = try Data(contentsOf: url)
            let object = try JSONSerialization.jsonObject(with: data)
            guard let dictionary = object as? [String: Any],
                  dictionary["format"] as? String == Self.manifestFormat,
                  dictionary["archive"] as? String == Self.archiveName else {
                throw RootImageUserDataError.invalidBackup("unsupported manifest format")
            }
        } catch let error as RootImageUserDataError {
            throw error
        } catch {
            throw RootImageUserDataError.invalidBackup(error.localizedDescription)
        }
    }

    /// Validate containment before the archive is ever fed to a root guest
    /// extraction process. Every member must be `root` or below it. Hardlinks
    /// must also stay below `root`, and no member may be emitted through a
    /// previously archived symlink path.
    private func validateBackupArchive(_ archive: URL) throws {
        let reader: LinuxArchiveReader
        do {
            reader = try LinuxArchiveReader(contentsOf: archive)
        } catch {
            throw RootImageUserDataError.invalidBackup("cannot read tar archive: \(error.localizedDescription)")
        }
        var entryCount = 0
        var sawRootDirectory = false
        var symlinkPaths: Set<String> = []
        do {
            while let entry = try reader.next() {
                entryCount += 1
                let path = normalizeTarPath(entry.name)
                guard isRootContained(path) else {
                    throw RootImageUserDataError.invalidBackup("archive member escapes /root: \(entry.name)")
                }
                for symlink in symlinkPaths {
                    if path == symlink || path.hasPrefix(symlink + "/") {
                        throw RootImageUserDataError.invalidBackup("archive member traverses archived symlink: \(entry.name)")
                    }
                }
                if path == "root", entry.type == .directory {
                    sawRootDirectory = true
                }
                if entry.type == .symbolicLink {
                    symlinkPaths.insert(path)
                }
                if let hardlink = entry.hardLinkTarget {
                    let target = normalizeTarPath(hardlink)
                    guard isRootContained(target) else {
                        throw RootImageUserDataError.invalidBackup("hardlink target escapes /root: \(hardlink)")
                    }
                }
            }
        } catch let error as RootImageUserDataError {
            throw error
        } catch {
            throw RootImageUserDataError.invalidBackup("cannot inspect tar archive: \(error.localizedDescription)")
        }
        guard entryCount > 0, sawRootDirectory else {
            throw RootImageUserDataError.invalidBackup("archive does not contain the guest root directory")
        }
    }

    private func normalizeTarPath(_ raw: String) -> String {
        var path = raw
        while path.hasPrefix("./") {
            path.removeFirst(2)
        }
        while path.hasSuffix("/"), path.count > 1 {
            path.removeLast()
        }
        return path
    }

    private func isRootContained(_ path: String) -> Bool {
        guard !path.hasPrefix("/"), !path.isEmpty else { return false }
        guard path == "root" || path.hasPrefix("root/") else { return false }
        return !path.split(separator: "/").contains("..")
    }
}
