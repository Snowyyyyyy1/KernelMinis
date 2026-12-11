/**
 * [INPUT]: depends on the explicit OffloadExecutionContext model in Execution/OffloadBridge
 * [OUTPUT]: exports OffloadInvocationMetadata, OffloadExecutionContextProviding, and TransitionalEnvironmentContextProvider
 * [POS]: public integration seam between facade session state and Execution/OffloadBridge; worker-owned coordinators can inject explicit context without depending on bridge internals
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Transport metadata available before an invocation is adapted. This mirrors
/// only public SwiptermKit invocation information and carries no private state.
public struct OffloadInvocationMetadata: Equatable, Sendable {
    public var commandName: String
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: String

    public init(
        commandName: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: String
    ) {
        self.commandName = commandName
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
    }
}

/// Facade integration point. A production implementation should use the
/// execution coordinator's explicit session/mount state; it must not read
/// iSH thread-local fs_context.
public protocol OffloadExecutionContextProviding: Sendable {
    func makeContext(for metadata: OffloadInvocationMetadata) async throws -> OffloadExecutionContext
}

/// Transition provider used before the facade resolver is wired. It reads
/// MINIS_SESSION_ID / MINIS_OWNER_ID / MINIS_FS_CONTEXT from the guest
/// environment as compatibility inputs, while still returning a fully explicit
/// context object to all downstream code.
public struct TransitionalEnvironmentContextProvider: OffloadExecutionContextProviding {
    public var mountTable: GuestMountTable
    public var timeout: TimeInterval?
    public var cancellationGrace: TimeInterval?

    public init(
        mountTable: GuestMountTable = .empty,
        timeout: TimeInterval? = nil,
        cancellationGrace: TimeInterval? = nil
    ) {
        self.mountTable = mountTable
        self.timeout = timeout
        self.cancellationGrace = cancellationGrace
    }

    public func makeContext(for metadata: OffloadInvocationMetadata) async throws -> OffloadExecutionContext {
        OffloadExecutionContext.transitional(
            workingDirectory: metadata.workingDirectory,
            environment: metadata.environment,
            mountTable: mountTable,
            timeout: timeout,
            cancellationGrace: cancellationGrace
        )
    }
}

public enum SwiptermOffloadIntegration {
    /// Programmatic spawns do not read interactive shell startup files. The
    /// execution coordinator must prepend this exact host-command directory.
    public static let requiredPATHPrefix = "/run/host-bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
}
