/**
 * [INPUT]: depends on Foundation file/URL APIs, AppLogger, and injected async seed-image-generator/runtime/backup/migration hooks
 * [OUTPUT]: exports RootImageManager, RootImageSetupState/Stage, RootImageSpacePolicy, RootImageDiskUsage, MinisExternalMountSpec, MinisHostShareResolver, and the transitional RootfsManager compatibility shell
 * [POS]: the owned root-image generate/reset/quarantine and host-share path-resolution layer for the Swipterm migration; it builds the image on the device from small bundled seed layers through the injected generator (the bundle never carries a built root.ext4), publishes setup progress, and does not expose ext4 as a host directory or read legacy user data itself
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import Foundation

struct RootImageDiskUsage: Equatable, Sendable {
    let logicalBytes: Int64
    let allocatedBytes: Int64
}

enum RootImageError: LocalizedError {
    case seedMissing
    case seedGeneratorUnavailable
    case insufficientSpace(required: Int64, available: Int64)
    case invalidImage(URL, String)
    case legacyMigrationRequired(URL)
    case legacyMigrationStatusMissing(URL)
    case userDataBackupUnavailable
    case userDataRestoreUnavailable
    case runtimeShutdownFailed(String)

    var errorDescription: String? {
        switch self {
        case .seedMissing:
            return "The bundled root image seed layers are missing from the app bundle."
        case .seedGeneratorUnavailable:
            return "No root image generator is registered, so the Linux root image cannot be created."
        case .insufficientSpace(let required, let available):
            let format = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
            return "Not enough free storage to create the Linux environment: \(format(required)) needed, \(format(available)) available. Free some space and try again."
        case .invalidImage(let url, let reason):
            return "Invalid root image at \(url.path): \(reason)."
        case .legacyMigrationRequired(let url):
            return "Legacy fakefs data exists at \(url.path). It must be migrated by the rootfs migration component before a clean root image can be installed; the data was left untouched."
        case .legacyMigrationStatusMissing(let url):
            return "The legacy migration component did not write its completion marker at \(url.path); the old fakefs tree was left untouched."
        case .userDataBackupUnavailable:
            return "Backing up guest /root data requires the runtime file-system export hook. The destructive reset was not started."
        case .userDataRestoreUnavailable:
            return "Restoring guest /root data requires the runtime file-system import hook."
        case .runtimeShutdownFailed(let message):
            return "The Linux runtime could not be shut down before root-image reset: \(message)"
        }
    }
}

/// Species of external mount shared by MountedFoldersManager with the future
/// execution facade. The field names intentionally mirror the facade's
/// ExternalMountSpec so the adapter is a one-to-one conversion.
struct MinisExternalMountSpec: Sendable, Equatable {
    let linuxDir: String
    let hostPath: String
    let readOnly: Bool
}

/// Pure host-share resolver for the Swipterm mount layout. Only paths under
/// `/var/minis` resolve to host URLs; ext4-internal paths deliberately return
/// nil because the sparse image is opaque on the host.
enum MinisHostShareResolver {
    static let sessionBuckets: Set<String> = ["attachments", "offloads", "workspace", "browser"]
    static let globalBuckets: Set<String> = ["memory", "skills", "shared", "mcp-servers"]

    static func hostURL(
        forGuestPath rawPath: String,
        sessionID: String?,
        sessionBase: URL,
        globalBucketURLs: [String: URL],
        externalMounts: [MinisExternalMountSpec]
    ) -> URL? {
        guard rawPath.hasPrefix("/"), isSafeGuestPath(rawPath) else { return nil }

        // External mounts win by longest prefix because they are user-selected
        // roots below /var/minis/mounts and must not fall through to a session
        // shadow directory. Boundary matching prevents /mounts/foo2 matching
        // a mount named foo.
        let sortedMounts = externalMounts.sorted { $0.linuxDir.count > $1.linuxDir.count }
        for mount in sortedMounts {
            guard isSafeGuestPath(mount.linuxDir) else { continue }
            if rawPath == mount.linuxDir {
                return URL(fileURLWithPath: mount.hostPath, isDirectory: true)
            }
            let prefix = mount.linuxDir + "/"
            if rawPath.hasPrefix(prefix) {
                let rel = String(rawPath.dropFirst(prefix.count))
                return URL(fileURLWithPath: mount.hostPath, isDirectory: true).appendingPathComponent(rel)
            }
        }

        let base = "/var/minis"
        guard rawPath == base || rawPath.hasPrefix(base + "/") else { return nil }
        guard rawPath != base else { return nil } // No single host directory represents the virtual union.

        let rest = String(rawPath.dropFirst((base + "/").count))
        let parts = rest.split(separator: "/", omittingEmptySubsequences: true)
        guard let bucket = parts.first.map(String.init), !bucket.isEmpty else { return nil }
        let suffix = parts.dropFirst().map(String.init).joined(separator: "/")

        func appendingSuffix(to root: URL) -> URL {
            suffix.isEmpty ? root : root.appendingPathComponent(suffix)
        }

        if sessionBuckets.contains(bucket) {
            guard let sessionID, isSafePathComponent(sessionID) else { return nil }
            return appendingSuffix(to: sessionBase
                .appendingPathComponent(sessionID, isDirectory: true)
                .appendingPathComponent(bucket, isDirectory: true))
        }
        if globalBuckets.contains(bucket), let root = globalBucketURLs[bucket] {
            return appendingSuffix(to: root)
        }
        return nil
    }

    static func isSafeGuestPath(_ path: String) -> Bool {
        guard !path.contains("\0"), !path.contains("//") else { return false }
        return !path.split(separator: "/").contains { $0 == ".." }
    }

    static func isSafePathComponent(_ component: String) -> Bool {
        !component.isEmpty && component != "." && component != ".." && !component.contains("/") && !component.contains("\0")
    }
}

enum RootImageSetupStage: Sendable, Equatable {
    case verifyingSeed
    case extracting(layer: String)
    case writingDisk
    case validating
}

/// Observable progress of first-launch (or post-reset) root image generation.
/// A failed or space-starved attempt leaves no installed image behind, so the
/// next launch or retry starts from a clean state.
enum RootImageSetupState: Sendable, Equatable {
    case idle
    case preparing(stage: RootImageSetupStage, fraction: Double)
    case insufficientSpace(required: Int64, available: Int64)
    case failed(message: String)
    case ready
}

extension Notification.Name {
    /// Posted from an arbitrary thread; userInfo["state"] is a RootImageSetupState.
    static let rootImageSetupStateDidChange = Notification.Name("RootImageSetupStateDidChange")
}

enum RootImageSpacePolicy {
    /// Generation writes roughly 16 MiB of allocated ext4 blocks and the builder
    /// holds no full-size temporary copy; the rest is headroom for the guest to
    /// grow the sparse disk (apk add, pip, caches). The 64 GiB logical size is
    /// deliberately not part of this check: the file is sparse.
    static let minimumAvailableBytes: Int64 = 512 << 20
}

/// RootImageManager owns the writable sparse ext4 image. It deliberately knows
/// nothing about guest file contents. Migration, export, import, and runtime
/// shutdown are injected seams owned by the execution/migration integration.
final class RootImageManager {
    static let shared = RootImageManager()

    typealias RuntimeShutdownHandler = @Sendable () async throws -> Void
    typealias LegacyMigrationHandler = @Sendable (_ legacyFakefsRoot: URL, _ completionMarker: URL) async throws -> Void
    typealias UserDataExportHandler = @Sendable (_ imageRoot: URL, _ destination: URL) async throws -> URL
    typealias UserDataRestoreHandler = @Sendable (_ backup: URL, _ imageRoot: URL) async throws -> Void
    /// Builds a complete metadata-v2 root image (swipterm.json + sparse root.ext4) into `staging`.
    typealias SeedImageGenerator = @Sendable (
        _ staging: URL,
        _ progress: @escaping @Sendable (RootImageSetupStage, Double) -> Void
    ) async throws -> Void

    private let logger = AppLogger(category: "RootImageManager")
    private let fm = FileManager.default
    private let stateLock = NSLock()
    private var runtimeShutdownHandler: RuntimeShutdownHandler?
    private var legacyMigrationHandler: LegacyMigrationHandler?
    private var userDataExportHandler: UserDataExportHandler?
    private var userDataRestoreHandler: UserDataRestoreHandler?
    private var seedImageGenerator: SeedImageGenerator?
    private var setupStateStorage: RootImageSetupState = .idle
    private var isGenerating = false

    private static let metadataName = "swipterm.json"
    private static let stagingPrefix = ".RootImage.installing-"
    private static let diskName = "root.ext4"

    /// Writable mutable image consumed by LinuxRuntime.Configuration.root.
    var rootImagePath: URL {
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("RootImage", isDirectory: true)
    }

    /// Historical fakefs root. This manager never reads its contents; the
    /// migration handler alone may inspect it before quarantine.
    var legacyFakefsRootPath: URL {
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("alpine-rootfs", isDirectory: true)
    }

    /// Move-aside location for both retired fakefs trees and replaced images.
    /// Nothing in this directory is treated as bootable or host-browsable.
    var quarantineRootPath: URL {
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("RootImageQuarantine", isDirectory: true)
    }

    /// Outside the ext4 image by design: a partial migration can never look
    /// like a successfully installed image merely because root.ext4 exists.
    var legacyMigrationCompletionMarker: URL {
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("RootImageMigration.complete.json")
    }

    private init() {}

    func setRuntimeShutdownHandler(_ handler: RuntimeShutdownHandler?) {
        stateLock.withLock { runtimeShutdownHandler = handler }
    }

    func setLegacyMigrationHandler(_ handler: LegacyMigrationHandler?) {
        stateLock.withLock { legacyMigrationHandler = handler }
    }

    func setSeedImageGenerator(_ generator: SeedImageGenerator?) {
        stateLock.withLock { seedImageGenerator = generator }
    }

    var setupState: RootImageSetupState {
        stateLock.withLock { setupStateStorage }
    }

    private func publish(_ state: RootImageSetupState) {
        stateLock.withLock { setupStateStorage = state }
        NotificationCenter.default.post(name: .rootImageSetupStateDidChange, object: self, userInfo: ["state": state])
    }

    func setUserDataHandlers(
        export: UserDataExportHandler?,
        restore: UserDataRestoreHandler?
    ) {
        stateLock.withLock {
            userDataExportHandler = export
            userDataRestoreHandler = restore
        }
    }

    private func handler<T>(_ keyPath: KeyPath<RootImageManager, T?>) -> T? {
        stateLock.withLock { self[keyPath: keyPath] }
    }

    private struct Metadata: Decodable {
        let version: Int
        let disk: String
    }

    static func isInstalled(at root: URL) -> Bool {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(metadataName)),
              let metadata = try? JSONDecoder().decode(Metadata.self, from: data),
              metadata.version == 2,
              metadata.disk == diskName else { return false }
        var isDirectory: ObjCBool = false
        let diskPath = root.appendingPathComponent(diskName).path
        return FileManager.default.fileExists(atPath: diskPath, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    var isInstalled: Bool {
        Self.isInstalled(at: rootImagePath)
    }

    func validateImage(at root: URL) throws {
        let metadataURL = root.appendingPathComponent(Self.metadataName)
        guard let data = try? Data(contentsOf: metadataURL),
              let metadata = try? JSONDecoder().decode(Metadata.self, from: data) else {
            throw RootImageError.invalidImage(root, "missing or unreadable version-2 swipterm.json")
        }
        guard metadata.version == 2, metadata.disk == Self.diskName else {
            throw RootImageError.invalidImage(root, "unsupported metadata version/disk")
        }
        let disk = root.appendingPathComponent(Self.diskName)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: disk.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw RootImageError.invalidImage(root, "root.ext4 is missing")
        }
    }

    /// Generate the root image from the bundled seed layers if no valid writable
    /// image exists. Existing invalid images are quarantined first. A legacy fakefs tree is
    /// never read or copied by this function itself; the injected migration must succeed and
    /// write its marker before that tree is moved aside.
    func installIfNeeded() async throws {
        if isInstalled {
            logger.info("[RootImage] already installed at \(rootImagePath.path)")
            return
        }

        if fm.fileExists(atPath: rootImagePath.path) {
            logger.warning("[RootImage] invalid/incomplete image present; quarantining before reinstall")
            _ = try quarantineImage(reason: "invalid-before-install")
        }

        if fm.fileExists(atPath: legacyFakefsRootPath.path) {
            guard let migration = handler(\.legacyMigrationHandler) else {
                throw RootImageError.legacyMigrationRequired(legacyFakefsRootPath)
            }
            try await migration(legacyFakefsRootPath, legacyMigrationCompletionMarker)
            guard fm.fileExists(atPath: legacyMigrationCompletionMarker.path) else {
                throw RootImageError.legacyMigrationStatusMissing(legacyMigrationCompletionMarker)
            }
            _ = try quarantineLegacyFakefs(reason: "migrated")
            if isInstalled {
                logger.info("[RootImage] legacy migration installed a verified image at \(rootImagePath.path)")
                UserDefaults.standard.set(true, forKey: "rootfs.freshInstall")
                return
            }
        }

        try await generateSeedImage()
    }

    /// Builds the image in a hidden staging directory and renames it into place
    /// only after validation, so an interrupted or failed run can never leave
    /// something at `rootImagePath` that looks bootable. Leftover staging
    /// directories from a killed run are removed before the next attempt.
    private func generateSeedImage() async throws {
        guard let generator = handler(\.seedImageGenerator) else {
            throw RootImageError.seedGeneratorUnavailable
        }
        let parent = rootImagePath.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        let alreadyGenerating = stateLock.withLock { () -> Bool in
            let previous = isGenerating
            isGenerating = true
            return previous
        }
        defer { if !alreadyGenerating { stateLock.withLock { isGenerating = false } } }
        if !alreadyGenerating { removeStaleStagingDirectories(in: parent) }

        if let available = availableCapacity(at: parent), available < RootImageSpacePolicy.minimumAvailableBytes {
            publish(.insufficientSpace(required: RootImageSpacePolicy.minimumAvailableBytes, available: available))
            throw RootImageError.insufficientSpace(required: RootImageSpacePolicy.minimumAvailableBytes, available: available)
        }

        let staging = parent.appendingPathComponent(Self.stagingPrefix + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        publish(.preparing(stage: .verifyingSeed, fraction: 0))
        do {
            logger.info("[RootImage] generating image from bundled seed layers into \(staging.path)")
            try await generator(staging) { [weak self] stage, fraction in
                self?.publish(.preparing(stage: stage, fraction: min(max(fraction, 0), 1)))
            }
            try validateImage(at: staging)
            try protectImageTree(staging)

            if fm.fileExists(atPath: rootImagePath.path) {
                _ = try quarantineImage(reason: "replaced-during-install")
            }
            try fm.moveItem(at: staging, to: rootImagePath)
            try protectImageTree(rootImagePath)
        } catch {
            publish(error is CancellationError ? .idle : .failed(message: error.localizedDescription))
            throw error
        }
        UserDefaults.standard.set(true, forKey: "rootfs.freshInstall")
        if let usage = try? diskUsage() {
            logger.info("[RootImage] generated sparse image logical=\(usage.logicalBytes) allocated=\(usage.allocatedBytes)")
        }
        publish(.ready)
    }

    private func removeStaleStagingDirectories(in parent: URL) {
        let names = (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(Self.stagingPrefix) {
            logger.warning("[RootImage] removing stale staging directory left by an interrupted run: \(name)")
            try? fm.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    private func availableCapacity(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let bytes = values?.volumeAvailableCapacityForImportantUsage else {
            logger.warning("[RootImage] could not read available capacity; skipping the free-space pre-check")
            return nil
        }
        return bytes
    }

    private func protectImageTree(_ root: URL) throws {
        var rootValues = URLResourceValues()
        rootValues.isExcludedFromBackup = true
        var mutableRoot = root
        try mutableRoot.setResourceValues(rootValues)
        let disk = root.appendingPathComponent(Self.diskName)
        var diskValues = URLResourceValues()
        diskValues.isExcludedFromBackup = true
        var mutableDisk = disk
        try? mutableDisk.setResourceValues(diskValues)
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: root.path)
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: disk.path)
        #endif
    }

    func diskUsage() throws -> RootImageDiskUsage {
        let disk = rootImagePath.appendingPathComponent(Self.diskName)
        let attrs = try fm.attributesOfItem(atPath: disk.path)
        let logical = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        var st = stat()
        var allocated: Int64 = 0
        if stat(disk.path, &st) == 0 {
            allocated = Int64(st.st_blocks) * 512
        } else if let values = try? disk.resourceValues(forKeys: [.totalFileAllocatedSizeKey]),
                  let size = values.totalFileAllocatedSize {
            allocated = Int64(size)
        }
        return RootImageDiskUsage(logicalBytes: logical, allocatedBytes: allocated)
    }

    /// Destructive reset seam. A requested backup is exported before any
    /// shutdown or image mutation so a missing/failed export leaves the running
    /// system undisturbed; the runtime is then shut down, the complete writable
    /// image is quarantined, and a fresh sparse seed is installed. The
    /// quarantined image is not deleted by this operation, but it is no longer
    /// bootable or user-visible.
    @discardableResult
    func reset(keepUserData: Bool = false) async throws -> URL? {
        var backupURL: URL?
        if keepUserData {
            guard let export = handler(\.userDataExportHandler) else {
                throw RootImageError.userDataBackupUnavailable
            }
            let destination = fm.temporaryDirectory
                .appendingPathComponent("root-image-user-data-\(UUID().uuidString)", isDirectory: true)
            backupURL = try await export(rootImagePath, destination)
        }

        if let shutdown = handler(\.runtimeShutdownHandler) {
            do {
                try await shutdown()
            } catch {
                throw RootImageError.runtimeShutdownFailed(error.localizedDescription)
            }
        } else {
            logger.warning("[RootImage] reset proceeding without a registered runtime shutdown hook; integration must register one before enabling the Swipterm backend")
        }

        if fm.fileExists(atPath: rootImagePath.path) {
            _ = try quarantineImage(reason: keepUserData ? "reset-with-export" : "reset-destructive")
        }
        try await installIfNeeded()
        logger.warning("[RootImage] reset complete; prior image quarantined, fresh image installed")
        return backupURL
    }

    func restoreUserData(from backupURL: URL) async throws {
        guard isInstalled else {
            throw RootImageError.invalidImage(rootImagePath, "no installed image to restore into")
        }
        guard let restore = handler(\.userDataRestoreHandler) else {
            throw RootImageError.userDataRestoreUnavailable
        }
        try await restore(backupURL, rootImagePath)
    }

    @discardableResult
    private func quarantineImage(reason: String) throws -> URL {
        try fm.createDirectory(at: quarantineRootPath, withIntermediateDirectories: true)
        let destination = uniqueQuarantineURL(prefix: "root-image", reason: reason)
        try fm.moveItem(at: rootImagePath, to: destination)
        logger.warning("[RootImage] quarantined image at \(destination.path) reason=\(reason)")
        return destination
    }

    @discardableResult
    func quarantineLegacyFakefs(reason: String) throws -> URL {
        try fm.createDirectory(at: quarantineRootPath, withIntermediateDirectories: true)
        let destination = uniqueQuarantineURL(prefix: "legacy-fakefs", reason: reason)
        try fm.moveItem(at: legacyFakefsRootPath, to: destination)
        logger.warning("[RootImage] quarantined legacy fakefs at \(destination.path) reason=\(reason)")
        return destination
    }

    private func uniqueQuarantineURL(prefix: String, reason: String) -> URL {
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let safeReason = reason.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return quarantineRootPath
            .appendingPathComponent("\(prefix)-\(stamp)-\(safeReason)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    }
}

/// The deprecated synchronous compatibility surface predates async image
/// composition. It is used only by pre-migration/debug callers; production
/// code must await RootImageManager directly. The bridge is justified there
/// because those callers already performed synchronous file I/O and because
/// migration itself is rejected before the bridge is entered.
private func awaitSynchronouslyForCompatibility(
    _ operation: @escaping @Sendable () async throws -> Void
) throws {
    final class CompletionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Result<Void, Error>?

        func store(_ result: Result<Void, Error>) {
            lock.lock()
            stored = result
            lock.unlock()
        }

        func load() -> Result<Void, Error>? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    let semaphore = DispatchSemaphore(value: 0)
    let box = CompletionBox()
    Task {
        do {
            try await operation()
            box.store(.success(()))
        } catch {
            box.store(.failure(error))
        }
        semaphore.signal()
    }
    semaphore.wait()
    guard let result = box.load() else {
        throw CocoaError(.coderReadCorrupt, userInfo: [NSLocalizedDescriptionKey: "Async compatibility operation did not complete."])
    }
    try result.get()
}

/// Transitional compatibility shell for callers that have not yet been
/// migrated by their owning workers. It preserves the old symbol surface so
/// the tree can compile during integration, but it does not recreate fakefs:
/// meta.db operations are explicit no-ops and the legacy data path is only a
/// diagnostic/quarantine location. New code must use RootImageManager and
/// MinisHostShareResolver directly.
@available(*, deprecated, message: "RootfsManager is a transitional compatibility shell; use RootImageManager or the execution facade.")
final class RootfsManager {
    static let shared = RootfsManager()
    private let logger = AppLogger(category: "RootfsManagerCompat")
    private init() {}

    var rootfsPath: URL { RootImageManager.shared.legacyFakefsRootPath }
    var dataPath: URL { rootfsPath.appendingPathComponent("data", isDirectory: true) }
    var isInstalled: Bool { RootImageManager.shared.isInstalled }
    var didResetWhileBooted: Bool { false }

    func installIfNeeded() throws {
        if FileManager.default.fileExists(atPath: RootImageManager.shared.legacyFakefsRootPath.path),
           !RootImageManager.shared.isInstalled {
            throw RootImageError.legacyMigrationRequired(RootImageManager.shared.legacyFakefsRootPath)
        }
        try awaitSynchronouslyForCompatibility {
            try await RootImageManager.shared.installIfNeeded()
        }
    }

    /// Legacy synchronous signature. New Swipterm integration must use the
    /// async RootImageManager reset so runtime shutdown is awaited. This
    /// compatibility path still quarantines rather than deletes.
    @discardableResult
    func reset(keepUserData: Bool = false) throws -> URL? {
        if keepUserData {
            throw RootImageError.userDataBackupUnavailable
        }
        if FileManager.default.fileExists(atPath: RootImageManager.shared.rootImagePath.path) {
            // Reuse the private move operation through a narrow synchronous
            // path. Runtime shutdown is intentionally not faked here; callers
            // that still use this symbol are pre-migration callers.
            let image = RootImageManager.shared.rootImagePath
            let quarantineRoot = RootImageManager.shared.quarantineRootPath
            try FileManager.default.createDirectory(at: quarantineRoot, withIntermediateDirectories: true)
            let destination = quarantineRoot.appendingPathComponent("root-image-legacy-reset-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.moveItem(at: image, to: destination)
        }
        try installIfNeeded()
        return nil
    }

    func restoreUserData(from backupURL: URL) throws {
        throw RootImageError.userDataRestoreUnavailable
    }

    func applyDefaultMountOverlay() {
        logger.warning("[Compat] applyDefaultMountOverlay ignored; Swipterm overlay content must be baked into the root image")
    }

    func stageFiles(from dir: URL, toLinuxDir linuxDir: String) throws {
        throw RootImageError.invalidImage(RootImageManager.shared.rootImagePath, "stageFiles is unavailable because root.ext4 is opaque; use the guest file-system API")
    }

    func ensureFakefsMetadata(for linuxPath: String, isDirectory: Bool, mode: UInt32? = nil) {
        // Host-backed /var/minis writes need no metadata registration. Guest
        // ext4 writes must go through the runtime filesystem instead.
    }

    func ensureParentDirsInMetaDB(for linuxPath: String) {}

    func removeFakefsPath(_ linuxPath: String) {}

    func registerSubtreeInMetaDB(hostRoot: URL) {}

    func getRootfsSize() throws -> Int64 {
        try RootImageManager.shared.diskUsage().allocatedBytes
    }
}
