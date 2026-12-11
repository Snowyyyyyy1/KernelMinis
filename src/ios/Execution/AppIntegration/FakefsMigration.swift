/**
 * [INPUT]: depends on Foundation file/stat APIs, SQLite3 read-only access, CryptoKit SHA256, SwiptermKit root-image build/archive APIs, RootImageSeedGenerator seed layers, and RootImageManager install locations
 * [OUTPUT]: exports FakefsMigration, the production legacy fakefs inventory, GNU tar export, ext4 composition, verification, and completion-marker implementation
 * [POS]: app integration component of src/ios/Execution; it owns fakefs-to-Swipterm data migration while RootImageManager owns install/quarantine ordering
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import CryptoKit
import Foundation
import SQLite3
import SwiptermKit

enum FakefsMigrationError: LocalizedError {
    case invalidSource(String)
    case inconsistent([String])
    case exportFailed(String)
    case imageBuildFailed(String)
    case verificationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidSource(let message):
            return "Legacy fakefs migration source is invalid: \(message)"
        case .inconsistent(let messages):
            let preview = messages.prefix(12).joined(separator: "\n  - ")
            return "Legacy fakefs migration is blocked because the source violates migration invariants:\n  - \(preview)"
        case .exportFailed(let message):
            return "Legacy fakefs tar export failed: \(message)"
        case .imageBuildFailed(let message):
            return "Migrated root-image composition failed: \(message)"
        case .verificationFailed(let message):
            return "Migrated root-image verification failed: \(message)"
        }
    }
}

private enum FakefsNodeKind: String, Codable, Sendable {
    case regular
    case directory
    case symlink
    case fifo
    case socket
    case characterDevice = "char-device"
    case blockDevice = "block-device"
    case missing
    case unknown
}

private enum FakefsAction: String, Codable, Sendable {
    case export
    case mountpoint
    case exclude
    case audit
}

private enum FakefsClassification: String, Codable, Sendable {
    case root
    case fakefs
    case hostBackedMountpoint = "host-backed-mountpoint"
    case hostBackedLeaf = "host-backed-leaf"
    case orphanData = "orphan-data"
}

private struct FakefsEntry: Sendable {
    var path: String
    var inode: Int64?
    var mode: UInt32?
    var uid: UInt32 = 0
    var gid: UInt32 = 0
    var rdev: UInt32 = 0
    var hostPath: String = ""
    var hostExists = false
    var hostKind: FakefsNodeKind = .missing
    var hostSize: UInt64 = 0
    var hostMTime: Int64 = 0
    var hostNLink: UInt64 = 0
    var classification: FakefsClassification = .fakefs
    var mountKind: String?
    var action: FakefsAction = .export
    var issues: [String] = []
    var warnings: [String] = []
    var sha256: String?
    var sparse = false
    var symlinkTarget: String?
    var hardlinkTarget: String?
    var synthetic = false
    var scannedOnly = false

    mutating func issue(_ text: String) {
        if !issues.contains(text) { issues.append(text) }
    }

    mutating func warn(_ text: String) {
        if !warnings.contains(text) { warnings.append(text) }
    }

    var type: FakefsNodeKind {
        guard let mode else { return .unknown }
        return FakefsMigrationNodeTypes.kind(forMode: mode)
    }
}

private struct FakefsScanNode: Sendable {
    var rel: String
    var path: String
    var kind: FakefsNodeKind
    var size: UInt64
    var mtime: Int64
    var nlink: UInt64
    var linkTarget: String?
    var linkResolvedInsideData = false
}

private struct FakefsMountRoot: Sendable {
    var path: String
    var kind: String
    var source: String
    var target: String?
    var targetInsideData = false
    var hostKind: FakefsNodeKind = .missing
}

private struct FakefsInventory: Sendable {
    var entries: [String: FakefsEntry] = [:]
    var scan: [String: FakefsScanNode] = [:]
    var mountRoots: [String: FakefsMountRoot] = [:]
    var errors: [String] = []
    var warnings: [String] = []
    var scanErrors: [String] = []

    mutating func error(_ text: String) {
        if !errors.contains(text) { errors.append(text) }
    }

    mutating func warn(_ text: String) {
        if !warnings.contains(text) { warnings.append(text) }
    }

    var blockingMessages: [String] {
        var result = errors
        for key in entries.keys.sorted() {
            guard let entry = entries[key] else { continue }
            for issue in entry.issues {
                result.append("\(entry.path.isEmpty ? "/" : entry.path): \(issue)")
            }
        }
        return result
    }

    func summary() -> [String: Int] {
        var actions: [String: Int] = [:]
        var classes: [String: Int] = [:]
        var types: [String: Int] = [:]
        for entry in entries.values {
            actions[entry.action.rawValue, default: 0] += 1
            classes[entry.classification.rawValue, default: 0] += 1
            types[entry.type.rawValue, default: 0] += 1
        }
        return [
            "entries": entries.count,
            "scannedEntries": scan.count,
            "mountRoots": mountRoots.count,
            "errors": errors.count,
            "entryIssues": entries.values.reduce(0) { $0 + $1.issues.count },
            "warnings": warnings.count + entries.values.reduce(0) { $0 + $1.warnings.count },
            "sparseFiles": entries.values.filter(\.sparse).count,
            "exportActions": actions[FakefsAction.export.rawValue] ?? 0,
            "mountpointActions": actions[FakefsAction.mountpoint.rawValue] ?? 0,
            "excludedActions": actions[FakefsAction.exclude.rawValue] ?? 0,
        ]
    }
}

private enum FakefsMigrationNodeTypes {
    static let fmt: UInt32 = 0o170000
    static let regular: UInt32 = 0o100000
    static let directory: UInt32 = 0o040000
    static let symlink: UInt32 = 0o120000
    static let fifo: UInt32 = 0o010000
    static let socket: UInt32 = 0o140000
    static let characterDevice: UInt32 = 0o020000
    static let blockDevice: UInt32 = 0o060000

    static func kind(forMode mode: UInt32) -> FakefsNodeKind {
        switch mode & fmt {
        case regular: return .regular
        case directory: return .directory
        case symlink: return .symlink
        case fifo: return .fifo
        case socket: return .socket
        case characterDevice: return .characterDevice
        case blockDevice: return .blockDevice
        default: return .unknown
        }
    }

    static func kind(forHostMode mode: UInt32) -> FakefsNodeKind {
        kind(forMode: mode)
    }
}

private func linuxDevMajor(_ dev: UInt32) -> UInt32 {
    (dev >> 8) & 0xfff
}

private func linuxDevMinor(_ dev: UInt32) -> UInt32 {
    (dev & 0xff) | ((dev >> 12) & ~0xff)
}

private func sha256File(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
        let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
        if chunk.isEmpty { break }
        chunk.withUnsafeBytes { buffer in
            hasher.update(bufferPointer: buffer)
        }
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

private func sha256Bytes(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private struct FakefsInventoryBuilder {
    static let staticBuckets: Set<String> = [
        "/var/minis/memory", "/var/minis/skills", "/var/minis/shared", "/var/minis/mcp-servers",
    ]
    static let sessionBuckets: Set<String> = [
        "/var/minis/offloads", "/var/minis/attachments", "/var/minis/workspace", "/var/minis/browser",
    ]
    static let minisBase = "/var/minis"
    static let externalMounts = "/var/minis/mounts"
    static let defaultBucketMode: UInt32 = FakefsMigrationNodeTypes.directory | 0o755

    let rootfs: URL
    let data: URL
    let metaDB: URL

    func build() throws -> FakefsInventory {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: data.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw FakefsMigrationError.invalidSource("missing data directory \(data.path)")
        }
        guard FileManager.default.fileExists(atPath: metaDB.path) else {
            throw FakefsMigrationError.invalidSource("missing meta.db \(metaDB.path)")
        }

        var inventory = FakefsInventory()
        let rows = try readMetaDB(&inventory)
        let scan = scanDataTree(&inventory)
        inventory.scan = scan.nodes
        for row in rows {
            var entry = FakefsEntry(path: row.path, inode: row.inode)
            fillHost(&entry, inventory: inventory)
            if row.duplicate {
                entry.issue("duplicate path blob in meta.db")
            }
            guard let stat = row.stat else {
                entry.issue("paths row has no stats row")
                inventory.entries[row.path] = entry
                continue
            }
            guard stat.count == 16 else {
                entry.issue("stat blob length is \(stat.count), expected 16")
                inventory.entries[row.path] = entry
                continue
            }
            entry.mode = littleEndianUInt32(stat, offset: 0)
            entry.uid = littleEndianUInt32(stat, offset: 4)
            entry.gid = littleEndianUInt32(stat, offset: 8)
            entry.rdev = littleEndianUInt32(stat, offset: 12)
            if !isCanonicalGuestPath(row.path) {
                entry.issue("path blob is not canonical normalized absolute form")
            }
            inventory.entries[row.path] = entry
        }
        classifyMounts(&inventory, dataRealPath: scan.realRoot)
        classifyEntries(&inventory)
        addScannedOnlyEntries(&inventory)
        synthesizeRequiredMountpoints(&inventory)
        try enrichRegularFiles(&inventory)
        analyzeHardlinks(&inventory)
        return inventory
    }

    private struct MetaRow {
        var path: String
        var inode: Int64
        var stat: Data?
        var duplicate: Bool
    }

    private func readMetaDB(_ inventory: inout FakefsInventory) throws -> [MetaRow] {
        let wal = metaDB.path + "-wal"
        if FileManager.default.fileExists(atPath: wal),
           let attributes = try? FileManager.default.attributesOfItem(atPath: wal),
           (attributes[.size] as? NSNumber)?.intValue ?? 0 > 0 {
            inventory.error("meta.db-wal is non-empty; copy may not represent a checkpointed quiescent rootfs")
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(metaDB.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open database"
            if let db { sqlite3_close(db) }
            throw FakefsMigrationError.invalidSource("cannot open meta.db read-only: \(message)")
        }
        defer { sqlite3_close(db) }

        func query(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw FakefsMigrationError.invalidSource("cannot prepare meta.db query: \(String(cString: sqlite3_errmsg(db)))")
            }
            return statement
        }

        do {
            let integrity = try query("pragma integrity_check")
            defer { sqlite3_finalize(integrity) }
            var integrityText = "not-run"
            if sqlite3_step(integrity) == SQLITE_ROW, let text = sqlite3_column_text(integrity, 0) {
                integrityText = String(cString: text)
            }
            if integrityText != "ok" {
                inventory.error("sqlite integrity_check returned: \(integrityText)")
            }

            let tablesStatement = try query("select name from sqlite_master where type = 'table'")
            defer { sqlite3_finalize(tablesStatement) }
            var tables: Set<String> = []
            while sqlite3_step(tablesStatement) == SQLITE_ROW {
                if let text = sqlite3_column_text(tablesStatement, 0) {
                    tables.insert(String(cString: text))
                }
            }
            let missing = ["paths", "stats", "meta"].filter { !tables.contains($0) }
            if !missing.isEmpty {
                inventory.error("meta.db missing required table(s): \(missing.joined(separator: ","))")
            }

            let statement = try query("select p.path, p.inode, s.stat from paths p left join stats s on s.inode = p.inode order by p.path")
            defer { sqlite3_finalize(statement) }
            var rows: [MetaRow] = []
            var seen: Set<String> = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let pathData = blobData(statement, column: 0)
                guard let path = String(data: pathData, encoding: .utf8) else {
                    inventory.error("meta.db contains a non-UTF-8 path blob; production migration refuses to guess its encoding")
                    continue
                }
                let inode = sqlite3_column_int64(statement, 1)
                let stat = sqlite3_column_type(statement, 2) == SQLITE_NULL ? nil : blobData(statement, column: 2)
                rows.append(MetaRow(path: path, inode: inode, stat: stat, duplicate: seen.contains(path)))
                seen.insert(path)
            }
            return rows
        } catch let error as FakefsMigrationError {
            throw error
        } catch {
            throw FakefsMigrationError.invalidSource("cannot read meta.db: \(error.localizedDescription)")
        }
    }

    private func blobData(_ statement: OpaquePointer, column: Int32) -> Data {
        let count = Int(sqlite3_column_bytes(statement, column))
        guard count > 0, let pointer = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: pointer, count: count)
    }

    private func littleEndianUInt32(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset]) |
            (UInt32(data[offset + 1]) << 8) |
            (UInt32(data[offset + 2]) << 16) |
            (UInt32(data[offset + 3]) << 24)
    }

    private struct ScanResult {
        var nodes: [String: FakefsScanNode]
        var realRoot: String
    }

    private func scanDataTree(_ inventory: inout FakefsInventory) -> ScanResult {
        var nodes: [String: FakefsScanNode] = [:]
        let rootPath = data.standardizedFileURL.path
        let realRoot = (data.resolvingSymlinksInPath().path as NSString).standardizingPath

        func scan(directory: String, rel: String) {
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: directory)
            } catch {
                inventory.scanErrors.append("scan failed at \(rel.isEmpty ? "." : rel): \(error.localizedDescription)")
                return
            }
            for name in names {
                let childRel = rel.isEmpty ? name : rel + "/" + name
                let childPath = directory + "/" + name
                var status = stat()
                guard lstat(childPath, &status) == 0 else {
                    inventory.scanErrors.append("lstat failed at \(childRel): errno \(errno)")
                    continue
                }
                let kind = FakefsMigrationNodeTypes.kind(forHostMode: UInt32(status.st_mode))
                let seconds = Int64(status.st_mtimespec.tv_sec)
                var node = FakefsScanNode(
                    rel: childRel,
                    path: childPath,
                    kind: kind,
                    size: UInt64(max(status.st_size, 0)),
                    mtime: seconds,
                    nlink: UInt64(status.st_nlink)
                )
                if kind == .symlink {
                    do {
                        let target = try FileManager.default.destinationOfSymbolicLink(atPath: childPath)
                        node.linkTarget = target
                        node.linkResolvedInsideData = resolveLink(target, relativeTo: (childPath as NSString).deletingLastPathComponent, dataRealRoot: realRoot).inside
                    } catch {
                        inventory.scanErrors.append("readlink failed at \(childRel): \(error.localizedDescription)")
                    }
                }
                nodes[childRel] = node
                if kind == .directory {
                    scan(directory: childPath, rel: childRel)
                }
            }
        }
        scan(directory: rootPath, rel: "")
        return ScanResult(nodes: nodes, realRoot: realRoot)
    }

    private func resolveLink(_ target: String, relativeTo directory: String, dataRealRoot: String) -> (path: String, inside: Bool) {
        let combined = target.hasPrefix("/") ? target : directory + "/" + target
        let standardized = (combined as NSString).standardizingPath
        let resolved = (URL(fileURLWithPath: standardized).resolvingSymlinksInPath().path as NSString).standardizingPath
        let root = dataRealRoot.hasSuffix("/") ? String(dataRealRoot.dropLast()) : dataRealRoot
        return (resolved, resolved == root || resolved.hasPrefix(root + "/"))
    }

    private func fillHost(_ entry: inout FakefsEntry, inventory: FakefsInventory) {
        let rel = guestToRelative(entry.path)
        entry.hostPath = rel.isEmpty ? data.path : data.path + "/" + rel
        if rel.isEmpty {
            entry.hostExists = true
            entry.hostKind = .directory
            entry.hostMTime = 0
            return
        }
        guard let node = inventory.scan[rel] else {
            entry.hostExists = false
            entry.hostKind = .missing
            return
        }
        entry.hostExists = true
        entry.hostKind = node.kind
        entry.hostSize = node.size
        entry.hostMTime = node.mtime
        entry.hostNLink = node.nlink
    }

    private func classifyMounts(_ inventory: inout FakefsInventory, dataRealPath: String) {
        var roots: [String: FakefsMountRoot] = [:]
        for path in Self.staticBuckets.sorted() {
            roots[path] = FakefsMountRoot(path: path, kind: "static", source: "semantic-bucket")
        }
        for path in Self.sessionBuckets.sorted() {
            roots[path] = FakefsMountRoot(path: path, kind: "session", source: "semantic-bucket")
        }
        let candidates = Set(inventory.entries.keys).union(inventory.scan.keys.map { relativeToGuest($0) })
        for path in candidates where isDirectChild(of: Self.externalMounts, path: path) {
            if roots[path] == nil {
                roots[path] = FakefsMountRoot(path: path, kind: "external", source: "external-mounts-namespace")
            }
        }
        for (rel, node) in inventory.scan where node.kind == .symlink {
            let guest = relativeToGuest(rel)
            if longestMountRoot(roots, path: guest) == nil {
                roots[guest] = FakefsMountRoot(
                    path: guest,
                    kind: "other",
                    source: "host-level-symlink",
                    target: node.linkTarget,
                    targetInsideData: node.linkResolvedInsideData,
                    hostKind: node.kind
                )
            }
        }
        for (path, mount) in roots {
            var mount = mount
            let rel = guestToRelative(path)
            if let node = inventory.scan[rel] {
                mount.hostKind = node.kind
                if node.kind == .symlink, mount.target == nil {
                    mount.target = node.linkTarget
                    mount.targetInsideData = node.linkResolvedInsideData
                }
            } else if inventory.entries[path] != nil {
                mount.hostKind = .missing
            }
            roots[path] = mount
        }
        inventory.mountRoots = roots
    }

    private func classifyEntries(_ inventory: inout FakefsInventory) {
        for key in inventory.entries.keys.sorted() {
            guard var entry = inventory.entries[key] else { continue }
            let mountRoot = longestMountRoot(inventory.mountRoots, path: entry.path)
            if entry.path.isEmpty {
                entry.classification = .root
                entry.action = .export
            } else if mountRoot == entry.path {
                entry.classification = .hostBackedMountpoint
                entry.mountKind = inventory.mountRoots[mountRoot ?? ""]?.kind
                entry.action = .mountpoint
            } else if mountRoot != nil {
                entry.classification = .hostBackedLeaf
                entry.mountKind = inventory.mountRoots[mountRoot ?? ""]?.kind
                entry.action = .exclude
            } else {
                entry.classification = .fakefs
                entry.action = .export
            }

            guard entry.action == .export else {
                if entry.action == .mountpoint, let mode = entry.mode {
                    let type = FakefsMigrationNodeTypes.kind(forMode: mode)
                    if type != .directory, type != .regular {
                        entry.issue("host-backed mountpoint has non-directory/non-file mode \(type.rawValue)")
                    }
                }
                inventory.entries[key] = entry
                continue
            }
            guard let mode = entry.mode else {
                entry.issue("missing stat metadata")
                inventory.entries[key] = entry
                continue
            }
            let type = FakefsMigrationNodeTypes.kind(forMode: mode)
            if type == .unknown {
                entry.issue("unknown file type bits in mode \(String(mode, radix: 8))")
            }
            if type == .socket {
                entry.issue("socket entries cannot be represented in tar/ext4 import stream")
            }
            guard entry.hostExists else {
                entry.issue("meta.db row has no data/ host entry")
                inventory.entries[key] = entry
                continue
            }

            if type == .directory, entry.hostKind != .directory {
                entry.issue("metadata says directory but host entry is \(entry.hostKind.rawValue)")
            } else if type == .regular, entry.hostKind != .regular {
                entry.issue("metadata says regular file but host entry is \(entry.hostKind.rawValue)")
            } else if type == .symlink {
                if entry.hostKind == .symlink {
                    entry.issue("host-level symlink conflicts with fakefs guest symlink representation")
                } else if entry.hostKind != .regular {
                    entry.issue("metadata says symlink but host entry is \(entry.hostKind.rawValue)")
                } else if let data = try? Data(contentsOf: URL(fileURLWithPath: entry.hostPath)) {
                    if data.isEmpty {
                        entry.issue("fakefs symlink target is empty")
                    } else if data.contains(0) {
                        entry.issue("fakefs symlink target contains NUL")
                    } else if let target = String(data: data, encoding: .utf8) {
                        entry.symlinkTarget = target
                    } else {
                        entry.issue("fakefs symlink target is not valid UTF-8; production migration refuses to guess its encoding")
                    }
                } else {
                    entry.issue("cannot read fakefs symlink target")
                }
            } else if type == .characterDevice || type == .blockDevice {
                if entry.hostKind != .regular, entry.hostKind != type {
                    entry.warn("device metadata is backed by host kind \(entry.hostKind.rawValue)")
                }
            } else if type == .fifo, entry.hostKind != .fifo, entry.hostKind != .regular {
                entry.warn("fifo metadata is backed by host kind \(entry.hostKind.rawValue)")
            }

            if entry.hostKind == .symlink, type != .symlink {
                entry.issue("host-level symlink escaped classification; refusing to copy it")
            }
            inventory.entries[key] = entry
        }
    }

    private func addScannedOnlyEntries(_ inventory: inout FakefsInventory) {
        let metaRels = Set(inventory.entries.values.filter { !$0.scannedOnly }.map { guestToRelative($0.path) })
        for rel in inventory.scan.keys.sorted() where !metaRels.contains(rel) {
            guard let node = inventory.scan[rel] else { continue }
            let guest = relativeToGuest(rel)
            var entry = FakefsEntry(
                path: guest,
                hostPath: node.path,
                hostExists: true,
                hostKind: node.kind,
                hostSize: node.size,
                hostMTime: node.mtime,
                hostNLink: node.nlink,
                scannedOnly: true
            )
            if let mountRoot = longestMountRoot(inventory.mountRoots, path: guest) {
                entry.mountKind = inventory.mountRoots[mountRoot]?.kind
                if mountRoot == guest {
                    entry.classification = .hostBackedMountpoint
                    entry.action = .audit
                    entry.warn("host-backed mountpoint has no meta.db row")
                } else {
                    entry.classification = .hostBackedLeaf
                    entry.action = .exclude
                    entry.warn("host-backed leaf bytes have no meta.db row; they belong to host share migration")
                }
            } else {
                entry.classification = .orphanData
                entry.action = .audit
                entry.issue("data/ host entry has no meta.db row")
            }
            inventory.entries[guest] = entry
        }
    }

    private func synthesizeRequiredMountpoints(_ inventory: inout FakefsInventory) {
        let requiredExport = [Self.minisBase, Self.externalMounts]
        let requiredMountpoints = Array(Self.staticBuckets) + Array(Self.sessionBuckets)
        for path in requiredExport where inventory.entries[path] == nil || inventory.entries[path]?.scannedOnly == true {
            var entry = FakefsEntry(path: path, mode: Self.defaultBucketMode, synthetic: true)
            entry.classification = .fakefs
            entry.action = .export
            fillHost(&entry, inventory: inventory)
            entry.warn("required /var/minis infrastructure directory was synthesized with uid=0 gid=0 mode=0755")
            inventory.entries[path] = entry
        }
        for path in requiredMountpoints where inventory.entries[path] == nil || inventory.entries[path]?.scannedOnly == true {
            var entry = FakefsEntry(path: path, mode: Self.defaultBucketMode, synthetic: true)
            entry.classification = .hostBackedMountpoint
            entry.mountKind = Self.staticBuckets.contains(path) ? "static" : "session"
            entry.action = .mountpoint
            fillHost(&entry, inventory: inventory)
            entry.warn("required host-backed mountpoint was synthesized with uid=0 gid=0 mode=0755")
            inventory.entries[path] = entry
        }
    }

    private func enrichRegularFiles(_ inventory: inout FakefsInventory) throws {
        for key in inventory.entries.keys.sorted() {
            guard var entry = inventory.entries[key], entry.action == .export, entry.hostExists, entry.type == .regular else { continue }
            do {
                entry.sha256 = try sha256File(URL(fileURLWithPath: entry.hostPath))
                var status = stat()
                if lstat(entry.hostPath, &status) == 0,
                   entry.hostSize >= 1024 * 1024,
                   UInt64(status.st_blocks) * 512 < entry.hostSize {
                    entry.sparse = true
                    entry.warn("sparse file is exported as dense tar data")
                }
            } catch {
                entry.issue("cannot read regular file bytes: \(error.localizedDescription)")
            }
            inventory.entries[key] = entry
        }
    }

    private func analyzeHardlinks(_ inventory: inout FakefsInventory) {
        var groups: [Int64: [String]] = [:]
        for (path, entry) in inventory.entries where entry.inode != nil && !entry.scannedOnly {
            groups[entry.inode ?? 0, default: []].append(path)
        }
        for (inode, paths) in groups where paths.count > 1 {
            let sorted = paths.sorted()
            let entries = sorted.compactMap { inventory.entries[$0] }
            if entries.contains(where: { $0.type != .regular }) {
                for path in sorted where inventory.entries[path] != nil {
                    inventory.entries[path]?.issue("shared inode \(inode) is not a regular-file hardlink group")
                }
                continue
            }
            let exported = sorted.filter { inventory.entries[$0]?.action == .export }
            let excluded = sorted.filter { inventory.entries[$0]?.action != .export }
            if !exported.isEmpty, !excluded.isEmpty {
                for path in sorted {
                    inventory.entries[path]?.issue("hardlink group crosses host-backed boundary: \(sorted.joined(separator: ", "))")
                }
                continue
            }
            guard let canonical = exported.first else { continue }
            let hashes = Set(exported.compactMap { inventory.entries[$0]?.sha256 })
            if hashes.count > 1 {
                for path in exported {
                    inventory.entries[path]?.issue("hardlink group content differs after host copy; preserving inode semantics would corrupt bytes")
                }
                continue
            }
            for path in exported.dropFirst() {
                inventory.entries[path]?.hardlinkTarget = canonical
            }
            inventory.entries[canonical]?.warn("canonical hardlink member for inode \(inode) with \(exported.count) paths")
        }
    }

    private func isCanonicalGuestPath(_ path: String) -> Bool {
        if path.isEmpty { return true }
        guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("//") else { return false }
        return !path.dropFirst().split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    private func isDirectChild(of parent: String, path: String) -> Bool {
        let prefix = parent + "/"
        guard path.hasPrefix(prefix) else { return false }
        let rest = String(path.dropFirst(prefix.count))
        return !rest.isEmpty && !rest.contains("/")
    }

    private func longestMountRoot(_ roots: [String: FakefsMountRoot], path: String) -> String? {
        roots.keys.filter { path == $0 || path.hasPrefix($0 + "/") }.max(by: { $0.count < $1.count })
    }

    private func guestToRelative(_ path: String) -> String {
        path.hasPrefix("/") ? String(path.dropFirst()) : path
    }

    private func relativeToGuest(_ rel: String) -> String {
        rel.isEmpty ? "" : "/" + rel
    }
}

private struct MigrationTarEntry: Sendable {
    var name: String
    var mode: UInt32
    var uid: UInt32
    var gid: UInt32
    var size: UInt64
    var mtime: Int64
    var typeFlag: UInt8
    var linkName: String?
    var deviceMajor: UInt32 = 0
    var deviceMinor: UInt32 = 0
    var source: URL?
}

private enum GNUTarWriter {
    static func write(entries: [MigrationTarEntry], to archive: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: archive.path) {
            try fm.removeItem(at: archive)
        }
        guard fm.createFile(atPath: archive.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: archive.path])
        }
        let output = try FileHandle(forWritingTo: archive)
        defer { try? output.close() }
        for entry in entries {
            try writeEntry(entry, output: output)
        }
        try output.write(contentsOf: Data(count: 1024))
    }

    private static func writeEntry(_ entry: MigrationTarEntry, output: FileHandle) throws {
        var nameData = Data(entry.name.utf8)
        if nameData.count > 100 {
            try writeLongName(nameData, typeFlag: UInt8(ascii: "L"), output: output)
            nameData = Data(entry.name.utf8.prefix(100))
        }
        var linkData = entry.linkName.map { Data($0.utf8) }
        if let link = linkData, link.count > 100 {
            try writeLongName(link, typeFlag: UInt8(ascii: "K"), output: output)
            linkData = Data(link.prefix(100))
        }

        var header = Data(count: 512)
        copyBytes(nameData, into: &header, offset: 0, max: 100)
        try writeOctal(UInt64(entry.mode & 0o7777), into: &header, offset: 100, length: 8)
        try writeOctal(UInt64(entry.uid), into: &header, offset: 108, length: 8)
        try writeOctal(UInt64(entry.gid), into: &header, offset: 116, length: 8)
        try writeOctal(entry.size, into: &header, offset: 124, length: 12)
        try writeOctal(UInt64(max(entry.mtime, 0)), into: &header, offset: 136, length: 12)
        for index in 148..<156 { header[index] = 0x20 }
        header[156] = entry.typeFlag
        if let linkData {
            copyBytes(linkData, into: &header, offset: 157, max: 100)
        }
        copyBytes(Data("ustar\0".utf8), into: &header, offset: 257, max: 6)
        copyBytes(Data("00".utf8), into: &header, offset: 263, max: 2)
        copyBytes(Data("root".utf8), into: &header, offset: 265, max: 32)
        copyBytes(Data("root".utf8), into: &header, offset: 297, max: 32)
        try writeOctal(UInt64(entry.deviceMajor), into: &header, offset: 329, length: 8)
        try writeOctal(UInt64(entry.deviceMinor), into: &header, offset: 337, length: 8)

        var checksum: UInt64 = 0
        for byte in header { checksum += UInt64(byte) }
        try writeChecksum(checksum, into: &header)
        try output.write(contentsOf: header)

        if entry.typeFlag == UInt8(ascii: "0"), entry.size > 0 {
            guard let source = entry.source else {
                throw FakefsMigrationError.exportFailed("regular tar entry has no source file: \(entry.name)")
            }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            var remaining = entry.size
            while remaining > 0 {
                let amount = Int(min(remaining, 1 << 20))
                guard let chunk = try input.read(upToCount: amount), !chunk.isEmpty else {
                    throw FakefsMigrationError.exportFailed("source file truncated while exporting: \(entry.name)")
                }
                try output.write(contentsOf: chunk)
                remaining -= UInt64(chunk.count)
            }
        }
        let remainder = Int(entry.size % 512)
        if remainder != 0 {
            try output.write(contentsOf: Data(count: 512 - remainder))
        }
    }

    private static func writeLongName(_ name: Data, typeFlag: UInt8, output: FileHandle) throws {
        var payload = name
        payload.append(0)
        let entry = MigrationTarEntry(
            name: "././@LongLink",
            mode: 0,
            uid: 0,
            gid: 0,
            size: UInt64(payload.count),
            mtime: 0,
            typeFlag: typeFlag,
            linkName: nil,
            source: nil
        )
        // Long-name entries carry their payload directly rather than a file.
        var header = Data(count: 512)
        copyBytes(Data(entry.name.utf8), into: &header, offset: 0, max: 100)
        try writeOctal(UInt64(entry.mode), into: &header, offset: 100, length: 8)
        try writeOctal(0, into: &header, offset: 108, length: 8)
        try writeOctal(0, into: &header, offset: 116, length: 8)
        try writeOctal(entry.size, into: &header, offset: 124, length: 12)
        try writeOctal(0, into: &header, offset: 136, length: 12)
        for index in 148..<156 { header[index] = 0x20 }
        header[156] = typeFlag
        copyBytes(Data("ustar\0".utf8), into: &header, offset: 257, max: 6)
        copyBytes(Data("00".utf8), into: &header, offset: 263, max: 2)
        var checksum: UInt64 = 0
        for byte in header { checksum += UInt64(byte) }
        try writeChecksum(checksum, into: &header)
        try output.write(contentsOf: header)
        try output.write(contentsOf: payload)
        if payload.count % 512 != 0 {
            try output.write(contentsOf: Data(count: 512 - payload.count % 512))
        }
    }

    private static func copyBytes(_ source: Data, into destination: inout Data, offset: Int, max: Int) {
        let count = min(source.count, max)
        destination.replaceSubrange(offset..<(offset + count), with: source.prefix(count))
    }

    private static func writeOctal(_ value: UInt64, into data: inout Data, offset: Int, length: Int) throws {
        let text = String(value, radix: 8)
        let bytes = Array(text.utf8)
        guard bytes.count < length else {
            throw FakefsMigrationError.exportFailed("tar numeric field overflow")
        }
        for (index, byte) in bytes.enumerated() {
            data[offset + index] = byte
        }
    }

    private static func writeChecksum(_ checksum: UInt64, into data: inout Data) throws {
        var field = Data(count: 8)
        let octal = String(checksum, radix: 8)
        let digits = Array(octal.utf8)
        guard digits.count <= 6 else {
            throw FakefsMigrationError.exportFailed("tar checksum overflow")
        }
        for (index, byte) in digits.enumerated() {
            field[index] = byte
        }
        field[6] = 0
        field[7] = 0x20
        data.replaceSubrange(148..<156, with: field)
    }
}

private struct FakefsTarExporter {
    func export(_ inventory: FakefsInventory, to archive: URL) throws -> Int {
        let messages = inventory.blockingMessages
        guard messages.isEmpty else {
            throw FakefsMigrationError.inconsistent(messages)
        }
        var tarEntries: [MigrationTarEntry] = []
        for path in inventory.entries.keys.sorted() {
            guard let entry = inventory.entries[path],
                  entry.action == .export || entry.action == .mountpoint,
                  entry.issues.isEmpty else { continue }
            tarEntries.append(try makeTarEntry(entry))
        }
        try GNUTarWriter.write(entries: tarEntries, to: archive)
        return tarEntries.count
    }

    private func makeTarEntry(_ entry: FakefsEntry) throws -> MigrationTarEntry {
        guard let mode = entry.mode else {
            throw FakefsMigrationError.exportFailed("missing mode for \(entry.path)")
        }
        let tarName = tarName(forGuestPath: entry.path)
        let type = entry.type
        let mountpoint = entry.action == .mountpoint
        if mountpoint, type != .directory, type != .regular {
            throw FakefsMigrationError.exportFailed("cannot synthesize mountpoint \(entry.path) with type \(type.rawValue)")
        }
        if mountpoint {
            return MigrationTarEntry(
                name: tarName,
                mode: mode,
                uid: entry.uid,
                gid: entry.gid,
                size: 0,
                mtime: entry.hostMTime,
                typeFlag: type == .directory ? UInt8(ascii: "5") : UInt8(ascii: "0"),
                linkName: nil,
                source: nil
            )
        }
        if let hardlink = entry.hardlinkTarget {
            return MigrationTarEntry(
                name: tarName,
                mode: mode,
                uid: entry.uid,
                gid: entry.gid,
                size: 0,
                mtime: entry.hostMTime,
                typeFlag: UInt8(ascii: "1"),
                linkName: self.tarName(forGuestPath: hardlink),
                source: nil
            )
        }
        switch type {
        case .directory:
            return MigrationTarEntry(name: tarName, mode: mode, uid: entry.uid, gid: entry.gid, size: 0, mtime: entry.hostMTime, typeFlag: UInt8(ascii: "5"), linkName: nil)
        case .regular:
            return MigrationTarEntry(name: tarName, mode: mode, uid: entry.uid, gid: entry.gid, size: entry.hostSize, mtime: entry.hostMTime, typeFlag: UInt8(ascii: "0"), linkName: nil, source: URL(fileURLWithPath: entry.hostPath))
        case .symlink:
            guard let target = entry.symlinkTarget, target.utf8.count <= 4095 else {
                throw FakefsMigrationError.exportFailed("invalid or too-long symlink target at \(entry.path)")
            }
            return MigrationTarEntry(name: tarName, mode: mode, uid: entry.uid, gid: entry.gid, size: 0, mtime: entry.hostMTime, typeFlag: UInt8(ascii: "2"), linkName: target)
        case .fifo:
            return MigrationTarEntry(name: tarName, mode: mode, uid: entry.uid, gid: entry.gid, size: 0, mtime: entry.hostMTime, typeFlag: UInt8(ascii: "6"), linkName: nil)
        case .characterDevice, .blockDevice:
            return MigrationTarEntry(
                name: tarName,
                mode: mode,
                uid: entry.uid,
                gid: entry.gid,
                size: 0,
                mtime: entry.hostMTime,
                typeFlag: type == .characterDevice ? UInt8(ascii: "3") : UInt8(ascii: "4"),
                linkName: nil,
                deviceMajor: linuxDevMajor(entry.rdev),
                deviceMinor: linuxDevMinor(entry.rdev)
            )
        case .socket:
            throw FakefsMigrationError.exportFailed("socket entry cannot be exported: \(entry.path)")
        case .missing, .unknown:
            throw FakefsMigrationError.exportFailed("unknown entry type at \(entry.path)")
        }
    }

    private func tarName(forGuestPath path: String) -> String {
        path.isEmpty ? "." : String(path.dropFirst(path.hasPrefix("/") ? 1 : 0))
    }
}

private struct MigrationVerification {
    func verifyTar(_ archive: URL, inventory: FakefsInventory, expectedEntries: Int) throws {
        let reader = try LinuxArchiveReader(contentsOf: archive)
        var count = 0
        var names: Set<String> = []
        while let entry = try reader.next() {
            count += 1
            names.insert(normalizeArchivePath(entry.name))
            guard !entry.name.hasPrefix("/"), !entry.name.split(separator: "/").contains("..") else {
                throw FakefsMigrationError.verificationFailed("migration tar contains unsafe path \(entry.name)")
            }
        }
        guard count == expectedEntries else {
            throw FakefsMigrationError.verificationFailed("migration tar entry count \(count) does not match export count \(expectedEntries)")
        }
        for entry in inventory.entries.values where entry.action == .export || entry.action == .mountpoint {
            guard entry.issues.isEmpty else { continue }
            let name = normalizeArchivePath(entry.path.isEmpty ? "." : String(entry.path.dropFirst()))
            if !names.contains(name) {
                throw FakefsMigrationError.verificationFailed("migration tar is missing \(entry.path)")
            }
        }
    }

    /// Re-export the composed ext4 image and verify every migration stream
    /// member that has externally visible content/type semantics. Metadata
    /// permissions are written by the tar importer but are not exposed by the
    /// current SwiptermKit archive reader, so this check intentionally covers
    /// path presence, type, file bytes, symlink targets, hardlink topology,
    /// and device/file kind rather than uid/gid/mode round-trip.
    func verifyImage(root: URL, inventory: FakefsInventory, work: URL) async throws {
        let reexport = work.appendingPathComponent("verification-export.tar.gz")
        try await LinuxRootImage.export(from: root, to: reexport) { _ in }
        let reader = try LinuxArchiveReader(contentsOf: reexport)
        var observed: [String: (type: LinuxFileType, size: Int64, symlink: String?, hardlink: String?, sha256: String?)] = [:]
        while let entry = try reader.next() {
            let name = normalizeArchivePath(entry.name)
            var hash: String?
            if entry.type == .regular, entry.hardLinkTarget == nil {
                let data = try reader.readToEnd()
                hash = sha256Bytes(data)
            }
            observed[name] = (entry.type, entry.size, entry.symbolicLinkTarget, entry.hardLinkTarget, hash)
        }

        var failures: [String] = []
        let requiredSeedEntries = [
            "bin/sh",
            "etc/minis-root-image",
            "sbin/init",
            "usr/local/sbin/minis-session-exec",
        ]
        for name in requiredSeedEntries where observed[name] == nil {
            failures.append("missing seed runtime entry /\(name)")
        }
        for path in inventory.entries.keys.sorted() {
            guard let entry = inventory.entries[path], entry.action == .export || entry.action == .mountpoint, entry.issues.isEmpty else { continue }
            if entry.path.isEmpty { continue }
            let name = normalizeArchivePath(String(entry.path.dropFirst()))
            guard let actual = observed[name] else {
                failures.append("missing \(entry.path)")
                continue
            }
            let expectedType: LinuxFileType = switch entry.type {
            case .directory: .directory
            case .regular: .regular
            case .symlink: .symbolicLink
            case .fifo: .fifo
            case .characterDevice: .characterDevice
            case .blockDevice: .blockDevice
            case .socket: .socket
            case .missing, .unknown: .unknown
            }
            if entry.hardlinkTarget == nil, actual.type != expectedType {
                failures.append("\(entry.path): type \(actual.type) != \(expectedType)")
                continue
            }
            if entry.action == .mountpoint {
                if entry.type == .regular, actual.size != 0 {
                    failures.append("\(entry.path): mountpoint file is not empty")
                }
                continue
            }
            if entry.type == .regular, entry.hardlinkTarget == nil {
                if actual.size != Int64(entry.hostSize) {
                    failures.append("\(entry.path): file size mismatch")
                    continue
                }
                if let expected = entry.sha256, let actualHash = actual.sha256, expected != actualHash {
                    failures.append("\(entry.path): file content hash mismatch")
                }
            }
            if entry.type == .symlink, actual.symlink != entry.symlinkTarget {
                failures.append("\(entry.path): symlink target mismatch")
            }
            if let hardlink = entry.hardlinkTarget {
                let expectedTarget = normalizeArchivePath(String(hardlink.dropFirst()))
                if let actualHardlink = actual.hardlink {
                    if normalizeArchivePath(actualHardlink) != expectedTarget {
                        failures.append("\(entry.path): hardlink target mismatch")
                    }
                } else if let canonical = inventory.entries[hardlink], actual.sha256 != canonical.sha256 {
                    failures.append("\(entry.path): hardlink content was not preserved")
                }
            }
        }
        guard failures.isEmpty else {
            throw FakefsMigrationError.verificationFailed(failures.prefix(20).joined(separator: "; ") + "; observed=" + observed.keys.sorted().prefix(30).joined(separator: ","))
        }
    }

    private func normalizeArchivePath(_ raw: String) -> String {
        var path = raw
        while path.hasPrefix("./") { path.removeFirst(2) }
        while path.hasSuffix("/"), path.count > 1 { path.removeLast() }
        return path == "." ? "." : path
    }
}

/// Production fakefs migration implementation. It preserves the prototype's
/// fail-closed policy: unresolved metadata/orphan inconsistencies block the
/// migration, and there is no silent override path in normal app operation.
enum FakefsMigration {
    static func migrate(legacyFakefsRoot: URL, completionMarker: URL) async throws {
        let fm = FileManager.default
        let inventory = try FakefsInventoryBuilder(
            rootfs: legacyFakefsRoot,
            data: legacyFakefsRoot.appendingPathComponent("data", isDirectory: true),
            metaDB: legacyFakefsRoot.appendingPathComponent("meta.db")
        ).build()
        let blocking = inventory.blockingMessages
        guard blocking.isEmpty else {
            throw FakefsMigrationError.inconsistent(blocking)
        }
        guard let seedDirectory = RootImageSeedGenerator.seedDirectory() else {
            throw RootImageError.seedMissing
        }
        // Fail on a damaged seed before any legacy data is read for export.
        _ = try RootImageSeedGenerator.verifiedLayers(in: seedDirectory)

        let work = fm.temporaryDirectory.appendingPathComponent("fakefs-migration-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let migrationTar = work.appendingPathComponent("migration.tar")
        let exportedCount = try FakefsTarExporter().export(inventory, to: migrationTar)
        let verification = MigrationVerification()
        try verification.verifyTar(migrationTar, inventory: inventory, expectedEntries: exportedCount)

        let staged = work.appendingPathComponent("MigratedRootImage", isDirectory: true)
        do {
            let builder = try LinuxRootImageBuilder(root: staged)
            try await RootImageSeedGenerator.addLayers(to: builder, directory: seedDirectory) { _, _ in }
            try await builder.add(.archive(at: migrationTar)) { _ in }
            try await builder.finish()
        } catch {
            throw FakefsMigrationError.imageBuildFailed(error.localizedDescription)
        }
        guard RootImageManager.isInstalled(at: staged) else {
            throw FakefsMigrationError.imageBuildFailed("staged migrated image is not valid metadata-v2 root image")
        }
        try await verification.verifyImage(root: staged, inventory: inventory, work: work)

        let report = makeReport(inventory: inventory, exportedEntries: exportedCount)
        let reportData = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        let reportURL = completionMarker.deletingLastPathComponent().appendingPathComponent("RootImageMigration.report.json")
        try fm.createDirectory(at: completionMarker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try reportData.write(to: reportURL, options: [.atomic])
        try reportData.write(to: completionMarker, options: [.atomic])

        let destination = RootImageManager.shared.rootImagePath
        guard !fm.fileExists(atPath: destination.path) else {
            throw FakefsMigrationError.imageBuildFailed("root image destination appeared during migration: \(destination.path)")
        }
        do {
            try fm.moveItem(at: staged, to: destination)
        } catch {
            try? fm.removeItem(at: completionMarker)
            throw FakefsMigrationError.imageBuildFailed("could not install verified migrated image: \(error.localizedDescription)")
        }
    }

    private static func makeReport(inventory: FakefsInventory, exportedEntries: Int) -> [String: Any] {
        var classificationCounts: [String: Int] = [:]
        var actionCounts: [String: Int] = [:]
        for entry in inventory.entries.values {
            classificationCounts[entry.classification.rawValue, default: 0] += 1
            actionCounts[entry.action.rawValue, default: 0] += 1
        }
        let mounts = inventory.mountRoots.keys.sorted().map { path -> [String: Any] in
            let mount = inventory.mountRoots[path]!
            return [
                "guestPath": path,
                "kind": mount.kind,
                "source": mount.source,
                "hostKindWhenCopied": mount.hostKind.rawValue,
                "targetScope": mount.targetInsideData ? "inside-data-anomaly" : (mount.target == nil ? "not-present-in-copy" : "outside-data"),
            ]
        }
        return [
            "format": "openminis-root-image-migration-complete-v1",
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "migrationFormat": "minis-rootfs-migration-manifest-v1-compatible",
            "summary": inventory.summary(),
            "classifications": classificationCounts,
            "actions": actionCounts,
            "exportedEntries": exportedEntries,
            "warnings": inventory.warnings + inventory.entries.values.sorted { $0.path < $1.path }.flatMap { entry in
                entry.warnings.map { "\(entry.path): \($0)" }
            },
            "mounts": mounts,
            "semantics": "guest-owned fakefs entries imported into ext4; host-backed /var/minis leaf bytes excluded and represented by empty mountpoints",
        ]
    }
}
