/**
 * [INPUT]: depends on Foundation value types and no SwiptermKit or OpenMinis internals
 * [OUTPUT]: exports OffloadExecutionContext, GuestMount, GuestMountTable, GuestPathResolver, and path translation errors
 * [POS]: explicit execution-context and guest-path model for Execution/OffloadBridge; sibling files consume it for routing, adapters, and cancellation
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Environment keys used only as transition inputs when a caller did not yet
/// inject an explicit context. They are never a replacement for the context.
public enum OffloadExecutionEnvironment {
    public static let sessionID = "MINIS_SESSION_ID"
    public static let ownerID = "MINIS_OWNER_ID"
    public static let filesystemRoutingToken = "MINIS_FS_CONTEXT"
}

/// The backing represented by a guest mount point.
public enum GuestMountBacking: Equatable, Sendable {
    /// Bytes are directly available on the host at this path.
    case hostDirectory(path: String, readOnly: Bool)
    /// Bytes live in the guest root image and cannot be opened as host paths.
    case guestImage
}

/// One longest-prefix mount-table entry. `guestPrefix` is always normalized to
/// a lexical absolute guest path by `GuestPathResolver.normalizeAbsolute`.
public struct GuestMount: Equatable, Sendable {
    public var guestPrefix: String
    public var backing: GuestMountBacking

    public init(guestPrefix: String, backing: GuestMountBacking) {
        self.guestPrefix = GuestPathResolver.normalizeAbsolute(guestPrefix)
        self.backing = backing
    }
}

/// Result of translating a guest path through the explicit mount table.
public enum ResolvedGuestPath: Equatable, Sendable {
    case hostPath(path: String, readOnly: Bool)
    case guestImagePath(String)
}

public enum OffloadPathTranslationError: Error, Equatable, Sendable {
    case relativePathWithoutWorkingDirectory(String)
    case pathEscapesGuestRoot(String)
    case noMountBacking(String)
}

/// Byte-preserving lexical guest-path helpers for the UTF-8 boundary exposed
/// by SwiptermKit host commands. This type deliberately does not resolve
/// symlinks; symlink semantics belong to the guest filesystem.
public enum GuestPathResolver {
    public static func normalizeAbsolute(_ path: String) -> String {
        precondition(path.hasPrefix("/"), "normalized guest paths must be absolute")
        var components: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." {
                continue
            }
            if part == ".." {
                if !components.isEmpty {
                    components.removeLast()
                }
                continue
            }
            components.append(String(part))
        }
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    public static func absolutize(_ path: String, workingDirectory: String) throws -> String {
        if path.hasPrefix("/") {
            return normalizeAbsolute(path)
        }
        guard !workingDirectory.isEmpty else {
            throw OffloadPathTranslationError.relativePathWithoutWorkingDirectory(path)
        }
        let base = workingDirectory.hasSuffix("/") ? String(workingDirectory.dropLast()) : workingDirectory
        return normalizeAbsolute(base + "/" + path)
    }
}

/// Explicit host/guest routing information for one invocation. Entries use
/// longest-prefix matching; the most specific mount wins.
public struct GuestMountTable: Equatable, Sendable {
    public var mounts: [GuestMount]

    public init(mounts: [GuestMount] = []) {
        self.mounts = mounts
    }

    public static let empty = GuestMountTable()

    public func mount(forGuestPath guestPath: String) -> GuestMount? {
        let normalized = GuestPathResolver.normalizeAbsolute(guestPath)
        return mounts
            .filter { mount in
                normalized == mount.guestPrefix ||
                    mount.guestPrefix == "/" ||
                    normalized.hasPrefix(mount.guestPrefix.hasSuffix("/") ? mount.guestPrefix : mount.guestPrefix + "/")
            }
            .max { lhs, rhs in lhs.guestPrefix.count < rhs.guestPrefix.count }
    }

    public func resolve(_ guestPath: String) throws -> ResolvedGuestPath {
        let normalized = GuestPathResolver.normalizeAbsolute(guestPath)
        guard let mount = mount(forGuestPath: normalized) else {
            throw OffloadPathTranslationError.noMountBacking(normalized)
        }
        switch mount.backing {
        case .guestImage:
            return .guestImagePath(normalized)
        case let .hostDirectory(hostRoot, readOnly):
            var relative = normalized
            if mount.guestPrefix != "/" {
                relative = String(normalized.dropFirst(mount.guestPrefix.count))
            }
            if relative.hasPrefix("/") {
                relative.removeFirst()
            }
            if relative.isEmpty {
                return .hostPath(path: hostRoot, readOnly: readOnly)
            }
            return .hostPath(path: hostRoot.hasSuffix("/") ? hostRoot + relative : hostRoot + "/" + relative, readOnly: readOnly)
        }
    }

    public func resolve(_ path: String, workingDirectory: String) throws -> ResolvedGuestPath {
        try resolve(GuestPathResolver.absolutize(path, workingDirectory: workingDirectory))
    }
}

/// Explicit execution identity and filesystem context for one host-command
/// invocation. `sessionID` is optional because interactive shell invocations
/// can be session-independent, but presence or absence is explicit rather than
/// inferred from a thread-local kernel structure.
public struct OffloadExecutionContext: Sendable {
    public var invocationID: UUID
    public var sessionID: String?
    public var ownerID: String?
    public var filesystemRoutingToken: UInt64?
    public var workingDirectory: String
    public var environment: [String: String]
    public var mountTable: GuestMountTable
    public var timeout: TimeInterval?
    public var cancellationGrace: TimeInterval?
    public var requestedAt: Date

    public init(
        invocationID: UUID = UUID(),
        sessionID: String?,
        ownerID: String? = nil,
        filesystemRoutingToken: UInt64? = nil,
        workingDirectory: String,
        environment: [String: String] = [:],
        mountTable: GuestMountTable = .empty,
        timeout: TimeInterval? = nil,
        cancellationGrace: TimeInterval? = nil,
        requestedAt: Date = Date()
    ) {
        self.invocationID = invocationID
        self.sessionID = sessionID
        self.ownerID = ownerID
        self.filesystemRoutingToken = filesystemRoutingToken
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.mountTable = mountTable
        self.timeout = timeout
        self.cancellationGrace = cancellationGrace
        self.requestedAt = requestedAt
    }

    /// Transition helper for the first Swipterm adapter. Facade code should
    /// pass explicit session identity instead of relying on these keys.
    public static func transitional(
        workingDirectory: String,
        environment: [String: String],
        mountTable: GuestMountTable,
        timeout: TimeInterval? = nil,
        cancellationGrace: TimeInterval? = nil
    ) -> OffloadExecutionContext {
        let token = environment[OffloadExecutionEnvironment.filesystemRoutingToken].flatMap(UInt64.init)
        return OffloadExecutionContext(
            sessionID: environment[OffloadExecutionEnvironment.sessionID],
            ownerID: environment[OffloadExecutionEnvironment.ownerID],
            filesystemRoutingToken: token,
            workingDirectory: workingDirectory,
            environment: environment,
            mountTable: mountTable,
            timeout: timeout,
            cancellationGrace: cancellationGrace
        )
    }

    public func resolveGuestPath(_ path: String) throws -> ResolvedGuestPath {
        try mountTable.resolve(path, workingDirectory: workingDirectory)
    }
}
