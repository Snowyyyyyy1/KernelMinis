/**
 * [INPUT]: depends on Foundation URL and FileManager
 * [OUTPUT]: exports MinisGlobalBucket and MinisExecutionLayout
 * [POS]: host/guest path layout contract for OpenMinis/Execution; SwiptermExecutionCoordinator mounts and resolves paths through it
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// One global `/var/minis` bucket. `hostURL` is deliberately injected: the
/// app owns App Group container resolution and the security decision that
/// mcp-servers stays outside the FileProvider-visible container.
public struct MinisGlobalBucket: Equatable, Sendable {
    public var name: String
    public var hostURL: URL
    public var guestPath: String
    public var hiddenGuestPath: String

    public init(name: String, hostURL: URL) {
        self.name = name
        self.hostURL = hostURL
        self.guestPath = "/var/minis/\(name)"
        self.hiddenGuestPath = "/run/minis-host/global/\(name)"
    }
}

/// The stable guest path contract shared by the iSH and Swipterm backends.
/// Per-session buckets are not directly mounted at `/var/minis/<bucket>`;
/// hidden virtiofs roots are mounted once and `minis-session-exec` bind-mounts
/// the per-session view inside each command's private mount namespace.
public struct MinisExecutionLayout: Sendable {
    public static let sessionBucketNames = ["attachments", "offloads", "workspace", "browser"]
    public static let hiddenSessionsGuestRoot = "/run/minis-host/sessions"
    public static let guestBasePath = "/var/minis"
    public static let externalMountsGuestBase = "/var/minis/mounts"

    public var sessionsHostRoot: URL
    public var globalBuckets: [MinisGlobalBucket]
    public var helperGuestPath: String

    public init(
        sessionsHostRoot: URL,
        globalBuckets: [MinisGlobalBucket],
        helperGuestPath: String = "/usr/local/sbin/minis-session-exec"
    ) {
        self.sessionsHostRoot = sessionsHostRoot
        self.globalBuckets = globalBuckets
        self.helperGuestPath = helperGuestPath
    }

    /// Convenience for tests and for the macOS harness. The iOS app must build
    /// the same shape from AIChatViewModel/SharedContainerStore paths at the
    /// integration boundary rather than re-resolving container URLs here.
    public init(
        sessionsHostRoot: URL,
        memoryHostRoot: URL,
        skillsHostRoot: URL,
        sharedHostRoot: URL,
        mcpServersHostRoot: URL,
        helperGuestPath: String = "/usr/local/sbin/minis-session-exec"
    ) {
        self.init(
            sessionsHostRoot: sessionsHostRoot,
            globalBuckets: [
                MinisGlobalBucket(name: "memory", hostURL: memoryHostRoot),
                MinisGlobalBucket(name: "skills", hostURL: skillsHostRoot),
                MinisGlobalBucket(name: "shared", hostURL: sharedHostRoot),
                MinisGlobalBucket(name: "mcp-servers", hostURL: mcpServersHostRoot),
            ],
            helperGuestPath: helperGuestPath
        )
    }

    public func sessionRootHostURL(sessionID: String) -> URL {
        sessionsHostRoot.appendingPathComponent(sessionID, isDirectory: true)
    }

    public func sessionBucketHostURL(sessionID: String, bucket: String) -> URL {
        sessionRootHostURL(sessionID: sessionID).appendingPathComponent(bucket, isDirectory: true)
    }

    /// Creates only directories owned by the execution layout. This method is
    /// intentionally non-destructive and never removes stale content.
    public func ensureHostDirectories(sessionID: String? = nil) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: sessionsHostRoot, withIntermediateDirectories: true)
        for bucket in globalBuckets {
            try fileManager.createDirectory(at: bucket.hostURL, withIntermediateDirectories: true)
        }
        if let sessionID {
            for bucket in Self.sessionBucketNames {
                try fileManager.createDirectory(
                    at: sessionBucketHostURL(sessionID: sessionID, bucket: bucket),
                    withIntermediateDirectories: true
                )
            }
        }
    }

    /// Guest directories that must exist before hidden roots or mount helper
    /// bind targets are used. Root images produced by the image builder already contain
    /// them; creating them here keeps older images explicit and idempotent.
    public var requiredGuestDirectories: [String] {
        var paths = [
            Self.guestBasePath,
            Self.externalMountsGuestBase,
            Self.hiddenSessionsGuestRoot,
        ]
        paths += Self.sessionBucketNames.map { "\(Self.guestBasePath)/\($0)" }
        for bucket in globalBuckets {
            paths.append(bucket.guestPath)
            paths.append(bucket.hiddenGuestPath)
        }
        return paths
    }

    public func guestPath(forSessionBucket bucket: String) -> String {
        "\(Self.guestBasePath)/\(bucket)"
    }

    /// Resolve host-backed `/var/minis` paths without consulting a runtime or
    /// thread-local state. External mounts are longest-prefix matched first
    /// because they are user-controlled and can theoretically overlap static
    /// prefixes; static global and session buckets then use exact prefix
    /// boundaries. Non-host-backed guest image paths return nil.
    public func hostURL(
        forGuestPath guestPath: String,
        sessionID: String?,
        externalMounts: [ExternalMountSpec] = []
    ) -> URL? {
        let normalized = normalizeGuestPath(guestPath)
        for mount in externalMounts.sorted(by: { $0.linuxDir.count > $1.linuxDir.count }) {
            let prefix = normalizeGuestPath(mount.linuxDir)
            if let tail = pathTail(under: prefix, path: normalized) {
                return appendTail(tail, to: URL(fileURLWithPath: mount.hostPath, isDirectory: true))
            }
        }

        for bucket in globalBuckets.sorted(by: { $0.guestPath.count > $1.guestPath.count }) {
            if let tail = pathTail(under: bucket.guestPath, path: normalized) {
                return appendTail(tail, to: bucket.hostURL)
            }
        }

        guard let sessionID else { return nil }
        for bucket in Self.sessionBucketNames {
            let prefix = self.guestPath(forSessionBucket: bucket)
            if let tail = pathTail(under: prefix, path: normalized) {
                return appendTail(tail, to: sessionBucketHostURL(sessionID: sessionID, bucket: bucket))
            }
        }
        return nil
    }

    private func appendTail(_ tail: String?, to base: URL) -> URL {
        guard let tail, !tail.isEmpty else { return base }
        return tail.split(separator: "/", omittingEmptySubsequences: true).reduce(base) { partial, component in
            partial.appendingPathComponent(String(component), isDirectory: false)
        }
    }

    private func pathTail(under prefix: String, path: String) -> String?? {
        let normalizedPrefix = normalizeGuestPath(prefix)
        if path == normalizedPrefix { return .some(nil) }
        let boundary = normalizedPrefix == "/" ? "/" : normalizedPrefix + "/"
        guard path.hasPrefix(boundary) else { return nil }
        return .some(String(path.dropFirst(boundary.count)))
    }

    /// Lexical normalization only. Symlink semantics belong to the guest
    /// filesystem and must not be approximated here.
    private func normalizeGuestPath(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        var components: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                if !components.isEmpty { components.removeLast() }
                continue
            }
            components.append(String(component))
        }
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }
}
